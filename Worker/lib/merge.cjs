'use strict';
const { isDeepStrictEqual } = require('node:util')
const crypto = require('node:crypto')
const k = require('./runtime.cjs')
const { text, val, id, index } = require('./entries.cjs')
const {
  fileKind, manifest, folderField, folderRevisions, broken, members, saveMembers,
  directories, setDirectories, folderList, folderState, mergeFolders,
  union, relocate, combineMembers
} = require('./attachments.cjs')

// Reconcile two snapshots of the same database. No clock-based tie breaking.
function reconcile(db,other,choices,backup,basis){
  if(db.groups.length!==1||other.groups.length!==1||id(db.getDefaultGroup())!==id(other.getDefaultGroup()))throw Error('unrelated')
  if(basis&&(basis.groups.length!==1||id(db.getDefaultGroup())!==id(basis.getDefaultGroup())))throw Error('unrelated')
  const a=index(db),b=index(other),ancestor=basis?index(basis):null
  const dead=d=>new Set(d.deletedObjects.filter(x=>x.uuid).map(id))
  const da=dead(db),dbb=dead(other)
  const conflicts=[],plan={conflicts,added:0,updated:0,retained:0,folders:0}
  const data=e=>[
    [...e.fields].map(([k,v])=>[k,text(v)]).sort(),[...e.tags].sort(),
    [...e.binaries].map(([k,v])=>[k,v.hash??v]).sort(),e.icon,e.customIcon?.id,e.fgColor,e.bgColor,
    e.overrideUrl,e.autoType,e.times.expires,e.times.expires?e.times.expiryTime:null,e.customData,e.qualityCheck
  ]
  const same=(x,y)=>isDeepStrictEqual(data(x),data(y))
  if(backup){
    // Preview exposes only names and states. Never serialize secrets or attachment bytes.
    if(backup.op==='inspectBackup'){
      const differences=[]
      for(const [key,y] of b.entries){
        if(b.trash.has(key))continue
        const x=a.entries.get(key)
        if(!x||a.trash.has(key)||!same(x,y)||broken(y)){
          differences.push({id:key,title:val(y,'Title')||'未命名',kind:val(y,'Cove Type')||'登录',
            state:broken(y)?'备份异常':!x?'仅备份':a.trash.has(key)?'已移入回收站':'内容不同'})
        }
      }
      return {rows:[],groups:[],version:'',differences,checked:b.entries.size,
        damaged:[...b.entries.values()].filter(broken).length}
    }
    const key=backup.ids?.[0],x=a.entries.get(key),y=b.entries.get(key)
    if(!y||b.trash.has(key)||broken(y)||a.groups.has(key))throw Error('invalid')
    for(const value of y.fields.values()){
      for(const m of text(value).matchAll(/\{REF:[A-Z]@I:([a-f0-9]{32})\}/ig)){
        const ref=m[1].toLowerCase()
        if(!a.entries.has(ref)||a.trash.has(ref))throw Error('referenced')
      }
    }
    const group=x&&!a.trash.has(key)?x.parentGroup:db.getDefaultGroup()
    const past=[...y.history,y]
    if(x){
      x.parentGroup.entries.splice(x.parentGroup.entries.indexOf(x),1)
      past.push(...x.history,x)
    }
    // Copy only the selected entry and its history, including native attachments.
    for(const entry of past){
      for(const bin of entry.binaries.values()){
        if(bin.hash&&!db.binaries.getValueByHash(bin.hash))db.binaries.addWithHash(bin)
      }
      const icon=entry.customIcon?.id
      if(icon&&!db.meta.customIcons.has(icon)&&other.meta.customIcons.has(icon))db.meta.customIcons.set(icon,other.meta.customIcons.get(icon))
    }
    y.history=[]
    for(const entry of past){
      if(y.history.some(prev=>same(prev,entry)))continue
      const saved=Object.assign(Object.create(Object.getPrototypeOf(entry)),entry,{history:[],parentGroup:undefined})
      if(entry===y){
        saved.fields=new Map(y.fields);saved.binaries=new Map(y.binaries)
        saved.times=Object.assign(Object.create(Object.getPrototypeOf(y.times)),y.times)
      }
      y.history.push(saved)
    }
    y.parentGroup=group;group.entries.push(y)
    db.deletedObjects=db.deletedObjects.filter(d=>!d.uuid||id(d)!==key)
    if(fileKind(y)){
      const restored=members(y),current=x&&fileKind(x)&&!broken(x)?members(x):new Map()
      for(const [uid,f] of current)if(!restored.has(uid))restored.set(uid,{...f,digest:null})
      for(const [uid,f] of restored){
        f.seen=union(f.seen,[...(current.get(uid)?.seen||[]),crypto.randomUUID()])
        f.moves=union(f.moves||[],current.get(uid)?.moves||[])
        relocate(f,f.name)
      }
      if(x&&fileKind(x)&&!broken(x))setDirectories(y,directories(y),restored,mergeFolders(y,x))
      saveMembers(y,restored)
    }
    y.times.update()
    return key
  }
  const label=e=>e?val(e,'Title')||'未命名':'已永久删除'
  const state=(e,map)=>!e?'已永久删除':(map.trash.has(id(e))?'回收站':'在用')+' · '+(e.times.lastModTime?.toISOString()||'').slice(0,19).replace('T',' ')+' UTC'
  function decide(key,x,y){
    const changed=[]
    if(x&&y){
      for(const f of new Set([...x.fields.keys(),...y.fields.keys()])){
        if(f==="Cove File Revision"||f===manifest)continue
        if(val(x,f)!==val(y,f))changed.push(({Title:'标题',UserName:'账号',URL:'网址',Password:'密码',Notes:'正文或备注',otp:'验证码','Cove Login Domains':'泛域名'})[f]||'自定义字段')
      }
      if(!(fileKind(x)&&fileKind(y))&&!isDeepStrictEqual([...x.binaries].map(([n,b])=>[n,b.hash]),[...y.binaries].map(([n,b])=>[n,b.hash])))changed.push('附件')
      if(id(x.parentGroup)!==id(y.parentGroup))changed.push('分组或回收站')
      if(!isDeepStrictEqual(x.tags,y.tags))changed.push('标签')
    }
    const reason=x&&y?[...new Set(changed)].join('、')||'其他属性':'一方已永久删除'
    conflicts.push({id:key,title:label(x||y)+(x&&y&&fileKind(x)&&fileKind(y)&&id(x.parentGroup)===id(y.parentGroup)?' · 文件包信息':''),left:state(x,a),right:state(y,b),reason})
    if(choices&&!['local','remote'].includes(choices[key]))throw Error('invalid')
    return choices?.[key]==='remote'
  }
  const take=new Map(),packages=new Map()
  const metadata=e=>{
    const info=data(e)
    info[0]=info[0].filter(([name])=>![manifest,folderField,folderRevisions,'Cove File Revision'].includes(name))
    info[2]=[]
    return info
  }
  const equalMeta=(a,b)=>isDeepStrictEqual(metadata(a),metadata(b))

  for(const key of new Set([...a.entries.keys(),...b.entries.keys()])){
    const x=a.entries.get(key),y=b.entries.get(key)
    let remote=false
    // For a local replica we know the exact common image. Compare membership
    // as well as contents. A one-sided move or permanent deletion wins over
    // the untouched branch, while delete versus edit requires a decision.
    const base=ancestor?.entries.get(key)
    if(base&&!broken(base)&&(!x||!broken(x))&&(!y||!broken(y))){
      const unchanged=(e,tree)=>e&&same(e,base)&&id(e.parentGroup)===id(base.parentGroup)&&tree.trash.has(key)===ancestor.trash.has(key)
      const left=!!unchanged(x,a),right=!!unchanged(y,b)
      if(left!==right){
        remote=left
        if(!x&&!da.has(key)||!y&&!dbb.has(key))remote=decide(key,x,y)
        else plan[remote?'updated':'retained']++
        take.set(key,remote)
        continue
      }
      if(!left&&x&&y&&!(fileKind(x)&&fileKind(y))&&
          (!same(x,y)||id(x.parentGroup)!==id(y.parentGroup)||a.trash.has(key)!==b.trash.has(key))){
        take.set(key,decide(key,x,y))
        continue
      }
    }
    if(x&&y){
      const moved=id(x.parentGroup)!==id(y.parentGroup)||a.trash.has(key)!==b.trash.has(key)
      if((broken(x)||broken(y))&&(moved||!same(x,y))){
        remote=decide(key,x,y)
        conflicts.at(-1).reason='文件包异常，无法逐文件合并。请选择保留的整包。'
        if(broken(x))conflicts.at(-1).left+=' · 异常'
        if(broken(y))conflicts.at(-1).right+=' · 异常'
      }else if(!moved&&fileKind(x)&&fileKind(y)&&!same(x,y)){
        if(!equalMeta(x,y)){
          const newer=y.history.some(h=>equalMeta(h,x)),older=x.history.some(h=>equalMeta(h,y))
          remote=newer!==older?newer:decide(key,x,y)
        }
        const merged=combineMembers(x,y,conflicts,choices)
        const normalize=m=>[...m.values()].map(f=>[f.id,f.name,f.digest,[...f.seen].sort()]).sort()
        const state=mergeFolders(x,y),dirs=folderList(state).filter(d=>d.on).map(d=>d.path)
        if(!isDeepStrictEqual(normalize(merged),normalize(members(remote?y:x)))||!isDeepStrictEqual(folderList(state),folderList(folderState(remote?y:x))))packages.set(key,{merged,dirs,state})
        plan[remote||packages.has(key)?'updated':'retained']++
      }else if(moved && fileKind(x)&&fileKind(y)){
        const newer=y.history.some(h=>same(x,h)),older=x.history.some(h=>same(y,h))
        remote=newer!==older?newer:decide(key,x,y)
        if(newer!==older)plan[newer?'updated':'retained']++
      }else if(moved)remote=decide(key,x,y)
      else if(!same(x,y)){
        const newer=y.history.some(h=>same(x,h)),older=x.history.some(h=>same(y,h))
        remote=newer!==older?newer:decide(key,x,y)
        if(newer!==older)plan[newer?'updated':'retained']++
      }
    }else if(x?dbb.has(key):da.has(key))remote=decide(key,x,y)
    else if(y){remote=true;plan.added++}
    else plan.retained++
    take.set(key,remote)
  }
  const targets=new Map(a.groups)
  for(const [key,g] of b.groups){
    if(g.uuid.equals(other.meta.recycleBinUuid)){
      if(choices){db.createRecycleBin();targets.set(key,db.getGroup(db.meta.recycleBinUuid))}
      continue
    }
    if(a.groups.has(key))continue
    if(da.has(key)||a.entries.has(key))throw Error('group')
    plan.folders++
    if(choices){
      const parent=targets.get(id(g.parentGroup))
      if(!parent)throw Error('group')
      const copy=Object.assign(Object.create(Object.getPrototypeOf(g)),g,{groups:[],entries:[],parentGroup:parent})
      parent.groups.push(copy);targets.set(key,copy)
    }
  }
  if(!choices)return plan
  for(const v of other.binaries.getAllWithHashes())if(!db.binaries.getValueByHash(v.hash))db.binaries.addWithHash(v)
  for(const [key,v] of other.meta.customIcons)if(!db.meta.customIcons.has(key))db.meta.customIcons.set(key,v)
  for(const [key,remote] of take){
    const x=a.entries.get(key),y=b.entries.get(key)
    const winner=remote?y:x,loser=remote?x:y
    if(remote&&x)x.parentGroup.entries.splice(x.parentGroup.entries.indexOf(x),1)
    if(!winner)continue
    if(remote){
      const parent=targets.get(id(winner.parentGroup))
      if(!parent||a.groups.has(key))throw Error('invalid')
      winner.parentGroup=parent;parent.entries.push(winner)
    }
    if(packages.has(key)){
      winner.pushHistory()
      const {merged,dirs,state}=packages.get(key)
      setDirectories(winner,dirs,merged,state)
      saveMembers(winner,merged)
    }
    if(loser){
      for(const h of [...loser.history,loser]){
        if(same(winner,h)||winner.history.some(prev=>same(prev,h)))continue
        const past=Object.assign(Object.create(Object.getPrototypeOf(h)),h,{history:[],parentGroup:undefined})
        winner.history.push(past)
      }
      winner.history.sort((l,r)=>l.lastModTime-r.lastModTime)
    }
  }
  const final=index(db),deleted=new Map()
  for(const d of [...db.deletedObjects,...other.deletedObjects]){
    if(d.uuid&&!final.entries.has(id(d))&&!final.groups.has(id(d)))deleted.set(id(d),d)
  }
  db.deletedObjects=[...deleted.values()]
  for(const [key,e] of final.entries){
    if(final.trash.has(key))continue
    for(const value of e.fields.values()){
      for(const m of text(value).matchAll(/\{REF:[A-Z]@I:([a-f0-9]{32})\}/ig)){
        const ref=m[1].toLowerCase()
        if((a.entries.has(ref)||b.entries.has(ref))&&(!final.entries.has(ref)||final.trash.has(ref)))throw Error('referenced')
      }
    }
  }
  return plan
}

module.exports = { reconcile }
