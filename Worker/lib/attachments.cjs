'use strict';
const k = require('./runtime.cjs')
const { val, id, index } = require('./entries.cjs')

const fileKind=e=>val(e,'Cove Type')==='文件'
const manifest='Cove File Package'
const crypto=require('node:crypto')
const identity=(...parts)=>crypto.createHash('sha256').update(JSON.stringify(parts)).digest('hex')
const validPath=p=>typeof p==='string'&&p.length<4096&&p.split('/').every(n=>n&&n!=='.'&&n!=='..'&&!/[\\:\x00-\x1f\x7f]/.test(n)&&Buffer.byteLength(n)<=255)
const fold=s=>s.normalize('NFC').toLowerCase()
const collides=(a,b)=>a===b||a.startsWith(b+'/')||b.startsWith(a+'/')
function stampFile(e){
  if(fileKind(e))e.fields.set('Cove File Revision',k.ProtectedValue.fromString(crypto.randomUUID()))
}
function beforeMove(e){if(broken(e))throw Error("invalid");if(fileKind(e)){e.pushHistory();stampFile(e)}}
// Each component is a multi-value register. The observed revision set survives
// KeePass history pruning. A null digest is a retained deletion, not an omission.
function members(e){
  const raw=val(e,manifest),list=raw?JSON.parse(raw):[]
  const map=new Map,keys=new Set
  if(!Array.isArray(list))throw Error('invalid')
  for(const f of list){
    if(typeof f.id!=='string'||!/^[a-f0-9-]{32,64}$/.test(f.id)||map.has(f.id)||!validPath(f.name)||!Array.isArray(f.seen)||!f.seen.length||f.seen.some(v=>typeof v!=='string'))throw Error('invalid')
    if(f.moves!==undefined&&(!Array.isArray(f.moves)||f.moves.some(v=>!f.seen.includes(v))))throw Error('invalid')
    if(f.digest!==null){
      if(typeof f.key!=='string'||keys.has(f.key))throw Error('invalid')
      keys.add(f.key)
      f.bin=e.binaries.get(f.key)
      // External KeePass edits retain the native entry and may replace its binary.
      const current=f.bin?.hash??null
      if(current!==f.digest){f.seen.push(identity(f.id,f.seen,current));f.digest=current}
    }
    map.set(f.id,f)
  }
  for(const [name,bin] of e.binaries){
    if(keys.has(name))continue
    const uid=identity(id(e),name)
    const fid=map.has(uid)?identity(uid,bin.hash):uid
    if(!validPath(name)||map.has(fid)||!bin.hash)throw Error('invalid')
    map.set(fid,{id:fid,name,key:name,digest:bin.hash,seen:[identity(fid,bin.hash)],bin})
  }
  return map
}
function live(map){return [...map.values()].filter(f=>f.digest!==null)}
const folderField='Cove Package Directories'
function directories(e){
  const list=JSON.parse(val(e,folderField)||'[]')
  if(!Array.isArray(list)||!list.every(validPath))throw Error('invalid')
  return list
}
// Keep the flat directory list for older clients. A separate observed revision
// set distinguishes removed empty directories from absent or newly added ones.
const folderRevisions='Cove Directory Revisions'
const union=(a,b)=>[...new Set([...a,...b])].sort()
const subset=(a,b)=>a.every(t=>b.includes(t))
function folderState(e){
  const log=JSON.parse(val(e,folderRevisions)||'[]')
  if(!Array.isArray(log))throw Error('invalid')
  const state=new Map()
  for(const record of log){
    const {path,on,seen}=record
    if(!validPath(path)||typeof on!=='boolean'||!Array.isArray(seen)||!seen.length||seen.some(t=>typeof t!=='string')||state.has(path))throw Error('invalid')
    state.set(path,record)
  }
  const live=new Set(directories(e))
  for(const path of new Set([...live,...state.keys()])){
    const prev=state.get(path),on=live.has(path)
    if(prev?.on!==on)state.set(path,{path,on,seen:[...(prev?.seen||[]),identity(id(e),path,prev?.seen,on)]})
  }
  return state
}
function mergeFolders(x,y){
  const state=folderState(x)
  for(const [path,b] of folderState(y)){
    const a=state.get(path)
    if(!a){state.set(path,b);continue}
    const on=subset(a.seen,b.seen)?b.on:subset(b.seen,a.seen)?a.on:a.on||b.on
    state.set(path,{path,on,seen:union(a.seen,b.seen)})
  }
  return state
}
const folderList=state=>[...state.values()].sort((a,b)=>a.path<b.path?-1:a.path>b.path?1:0)
function setDirectories(e,dirs,map,state=folderState(e)){
  const paths=live(map).map(f=>fold(f.name))
  const filtered=[...new Set(dirs)].filter(d=>!paths.some(p=>p===fold(d)||fold(d).startsWith(p+'/'))).sort()
  const present=new Set(filtered)
  for(const path of new Set([...state.keys(),...present])){
    const prev=state.get(path),on=present.has(path)
    if(prev?.on!==on)state.set(path,{path,on,seen:union(prev?.seen||[],[crypto.randomUUID()])})
  }
  if(state.size)e.fields.set(folderRevisions,k.ProtectedValue.fromString(JSON.stringify(folderList(state))))
  if(filtered.length)e.fields.set(folderField,k.ProtectedValue.fromString(JSON.stringify(filtered)))
  else e.fields.delete(folderField)
}
function broken(e){
  if(!e||!fileKind(e))return false
  try{members(e);folderState(e);return false}catch{return true}
}
function fileMetadata(e){
  if(broken(e))return {isolated:true,guarded:true}

  if(!fileKind(e))return {}
  const attachments=live(members(e)).map(f=>({id:f.id,name:f.name,size:f.bin.value.byteLength,digest:f.digest,version:f.seen.length}))
  return {attachments,directories:directories(e),guarded:val(e,'Cove Touch')==='Yes',accountID:val(e,'Cove Linked Account')||undefined}
}
function saveMembers(e,map){
  if(live(map).reduce((sum,f)=>sum+f.bin.value.byteLength,0)>64*1024*1024)throw Error('capacity')
  const paths=[],list=[]
  e.binaries.clear()
  for(const f of [...map.values()].sort((x,y)=>x.id.localeCompare(y.id))){
    const {id,name,digest,seen,bin}=f
    if(!validPath(name))throw Error('invalid')
    let key
    if(digest!==null){
      if(!bin||bin.hash!==digest||paths.some(p=>collides(p,fold(name))))throw Error('invalid')
      paths.push(fold(name))
      key=name.split('/').pop()
      if(e.binaries.has(key))key=id+'-attachment'
      if(e.binaries.has(key))throw Error('invalid')
      e.binaries.set(key,bin)
    }
    list.push({id,name,key,digest,moves:f.moves,seen:[...new Set(seen)].sort()})
  }
  e.fields.set(manifest,k.ProtectedValue.fromString(JSON.stringify(list)))
  stampFile(e);e.times.update()
}
function allFolders(dirs,map){
  const paths=new Set(dirs)
  for(const name of [...dirs,...live(map).map(f=>f.name)]){
    const parts=name.split('/')
    while(parts.length>1){parts.pop();paths.add(parts.join('/'))}
  }
  return paths
}
function relocate(f,name,revision=crypto.randomUUID()){
  f.name=name;f.moves=union(f.moves||[],[revision]);f.seen=union(f.seen,[revision])
}
function editPath(map,dirs,r){
  const old=r.ids[1],dest=r.name
  const files=live(map),folders=allFolders(dirs,map)
  const moving=r.op==='moveMember',isDir=folders.has(old)
  if(r.op==='removeFolder'){
    if(!isDir||files.some(f=>f.name.startsWith(old+'/'))||dirs.some(d=>d.startsWith(old+'/')))throw Error('path')
    return dirs.filter(d=>d!==old)
  }
  if(!validPath(dest)||moving&&(!validPath(old)||dest===old||(!isDir&&!files.some(f=>f.name===old))))throw Error('path')
  const under=p=>moving&&(p===old||p.startsWith(old+'/'))
  if(moving&&isDir&&fold(dest).startsWith(fold(old)+'/'))throw Error('path')
  if([...folders].some(d=>!under(d)&&fold(d)===fold(dest))||
     files.some(f=>!under(f.name)&&collides(fold(f.name),fold(dest))))throw Error('path')
  if(!moving)return [...dirs,dest]
  // Retain parent folders even when moving their last child out.
  const result=[...folders].map(d=>under(d)?dest+d.slice(old.length):d)
  for(const f of files)if(under(f.name))relocate(f,dest+f.name.slice(old.length))
  if(!result.every(validPath)||!files.every(f=>validPath(f.name)))throw Error('path')
  return result
}
async function importFiles(db,r){
  const {entries,trash,groups,names}=index(db)
  const target=r.ids?.[0]
  let e=entries.get(target)
  if(target){
    if(!e||trash.has(target)||!fileKind(e)||broken(e))throw Error('invalid')
    e.pushHistory()
  }else{
    if(!names.some(g=>g.id===r.parent)||!Array.isArray(r.files)||(!r.files.length&&!r.name?.trim()))throw Error('invalid')
    e=db.createEntry(groups.get(r.parent))
    e.fields.set('Title',r.name?.trim()||r.files[0].name)
    e.fields.set('Cove Type','文件')
  }
  const map=members(e)
  let dirs=directories(e)
  let total=0
  if(['moveMember','makeFolder','removeFolder'].includes(r.op))dirs=editPath(map,dirs,r)
  else if(r.op==='removeMember'){
    const f=map.get(r.ids?.[1])
    if(!f?.digest||f.digest!==r.name)throw Error('invalid')
    f.digest=null;f.seen.push(crypto.randomUUID())
  }else{
    if(!r.files?.length&&target)throw Error('invalid')
    for(const file of r.files){
      const name=file.name
      if(!validPath(name))throw Error('invalid')
      if(file.directory===true){
        if(live(map).some(f=>fold(f.name)===fold(name)||fold(name).startsWith(fold(f.name)+'/')))throw Error('path')
        dirs.push(name);continue
      }
      if(dirs.some(d=>fold(d)===fold(name)||fold(d).startsWith(fold(name)+'/')))throw Error('path')
      const bytes=Uint8Array.from(Buffer.from(file.data,'base64'))
      total+=bytes.length
      if(bytes.length>8*1024*1024||total>16*1024*1024)throw Error('invalid')
      const old=live(map).find(f=>fold(f.name)===fold(name))
      if(old ? old.id!==file.replaceID||old.digest!==file.previous : file.replaceID!=null)throw Error('invalid')
      const bin=await db.createBinary(k.ProtectedValue.fromBinary(bytes.buffer))
      if(bin.hash!==file.digest)throw Error('verification')
      const f=old??{id:crypto.randomUUID(),name,seen:[]}
      f.digest=bin.hash;f.bin=bin;f.seen.push(crypto.randomUUID());map.set(f.id,f)
    }
  }
  setDirectories(e,dirs,map)
  saveMembers(e,map)
  return id(e)
}
function exportFile(db,r){
  const {entries,trash}=index(db),key=r.ids?.[0],e=entries.get(key)
  if(!e||!fileKind(e)||trash.has(key)||broken(e))throw Error('invalid')
  const rows=live(members(e))
  function encode(f){
    const v=f.bin.value,bytes=Buffer.from(v instanceof k.ProtectedValue?v.getBinary():v)
    try{return bytes.toString('base64')}finally{bytes.fill(0)}
  }
  const result={rows:[],groups:[],version:''}
  if(r.op==='exportPackage'){
    if(rows.reduce((sum,f)=>sum+f.bin.value.byteLength,0)>64*1024*1024)throw Error('capacity')
    result.contents=Object.fromEntries(rows.map(f=>[f.id,encode(f)]))
  }else{
    const f=rows.find(x=>x.name===r.name)
    if(!f)throw Error('invalid')
    result.attachment=encode(f)
  }
  return result
}
function combineMembers(x,y,conflicts,choices){
  const l=members(x),r=members(y),all=new Map()
  const status=f=>f.digest===null?'已删除':f.name+' · '+f.bin.value.byteLength+' 字节 · '+f.digest.slice(0,12)
  for(const uid of [...new Set([...l.keys(),...r.keys()])].sort()){
    const a=l.get(uid),b=r.get(uid)
    if(!a||!b){all.set(uid,{...(a||b)});continue}
    const left=subset(a.seen,b.seen),right=subset(b.seen,a.seen)
    const am=a.moves||[],bm=b.moves||[],moves=union(am,bm)
    const writes=f=>f.seen.filter(v=>!(f.moves||[]).includes(v))
    let chosen=a
    if(left!==right)chosen=left?b:a
    else {
      // Independent name and content changes commute. Delete vs move,
      // divergent names, and divergent writes require a file-level decision.
      const aw=writes(a),bw=writes(b)
      const nameConflict=a.name!==b.name&&subset(am,bm)===subset(bm,am)
      const contentConflict=a.digest!==b.digest&&(!a.digest||!b.digest||subset(aw,bw)===subset(bw,aw))
      if(nameConflict||contentConflict){
        const key=id(x)+':'+uid
        conflicts.push({id:key,title:val(x,'Title')+' / '+a.name,left:status(a),right:status(b),reason:nameConflict?'文件路径冲突':'文件内容或删除状态冲突'})
        if(choices&&!['local','remote'].includes(choices[key]))throw Error('invalid')
        if(choices?.[key]==='remote')chosen=b
      }else{
        chosen={...(subset(aw,bw)?b:a),name:subset(am,bm)?b.name:a.name}
      }
    }
    all.set(uid,{...chosen,moves:moves.length?moves:undefined,seen:union(a.seen,b.seen)})
  }
  // Concurrent independent additions at the same path are distinct backups.
  const paths=[]
  for(const f of live(all)){
    if(paths.some(p=>collides(p,fold(f.name)))){
      const parts=f.name.split('/')
      // Rename the first blocked component, retaining the enclosing directory.
      let i=parts.findIndex((_,j)=>paths.includes(fold(parts.slice(0,j+1).join('/'))))
      if(i<0)i=parts.length-1
      const suffix=Array.from(parts[i]).slice(-50).join('')
      let n=0
      do{
        parts[i]='副本-'+f.id.slice(0,8)+'-'+(++n)+'-'+suffix
        f.name=parts.join('/')
      }while(paths.some(p=>collides(p,fold(f.name))))
      relocate(f,f.name,identity(f.id,f.seen,f.name))
    }
    paths.push(fold(f.name))
  }
  return all
}

module.exports = {
  fileKind, manifest, folderField, folderRevisions, fileMetadata, broken,
  stampFile, beforeMove, importFiles, exportFile, members, saveMembers,
  directories, setDirectories, folderList, folderState, mergeFolders,
  union, relocate, combineMembers
}
