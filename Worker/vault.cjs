'use strict';
// Only the Swift parent owns the vault path. Both protocols use the same dispatcher.
const fs = require('node:fs')
const { isDeepStrictEqual } = require('node:util')
const k = require('./lib/runtime.cjs')
const { text, val, index } = require('./lib/entries.cjs')
const { beforeMove, importFiles, exportFile } = require('./lib/attachments.cjs')
const { view, fingerprint } = require('./lib/view.cjs')
const { change, metadata, moveRows } = require('./lib/changes.cjs')
const { reconcile } = require('./lib/merge.cjs')

async function request(r,session){
  if(r.op==="parseKube" && !r.password && !session?.db)return require("./lib/kube.cjs").parseKube(r)
  // Only the active, byte-for-byte identical file may reuse an unlocked object.
  const cached=session?.blob && session.blob===r.blob && !['open','create'].includes(r.op) ? session.db : null
  if(session){session.db=null;session.blob=null}
  const credentials=new k.Credentials(k.ProtectedValue.fromString(r.password))
  if(!r.password)throw Error('invalid')
  if(r.op==='upgrade41' || r.op==='rollback41'){
    return require('./lib/migration.cjs').migrate(r,credentials)
  }
  let db
  if(r.op==='create'){
    db=k.Kdbx.create(credentials,'Cove')
    require('./lib/migration.cjs').configure41(db)
    for(const n of ['工作','个人'])db.createGroup(db.getDefaultGroup(),n)
  }else db=cached || await k.Kdbx.load(Uint8Array.from(Buffer.from(r.blob,'base64')).buffer,credentials)
  if(r.op==='exportFile'||r.op==='exportPackage'){
    const result=exportFile(db,r)
    if(session){session.db=db;session.blob=r.blob}
    return result
  }
  if(r.op==='history'){
    const e=index(db).entries.get(r.ids?.[0])
    if(!e||val(e,'Cove Type')!=='安全笔记')throw Error('invalid')
    const revisions=e.history.filter(h=>val(h,'Cove Type')==='安全笔记').reverse().map(h=>({
      title:val(h,'Title'),notes:val(h,'Notes'),date:h.times.lastModTime?.toISOString()||''}))
    return {rows:[],groups:[],version:'',revisions}
  }
  if(r.op==='open'){
    if(session){session.db=db;session.blob=r.blob}
    return view(db)
  }
  let selected=''
  if(r.op==='inspectBackup'||r.op==='recoverEntry'){
    const other=await k.Kdbx.load(Uint8Array.from(Buffer.from(r.other,'base64')).buffer,credentials)
    const result=reconcile(db,other,null,r)
    if(r.op==='inspectBackup')return result
    selected=result
  }else if(r.op==='mergePreview'||r.op==='mergeApply'){
    const other=await k.Kdbx.load(Uint8Array.from(Buffer.from(r.other,'base64')).buffer,credentials)
    const preview=r.op==='mergePreview'
    if(!preview && !r.choices)throw Error('invalid')
    const basis=r.basis?await k.Kdbx.load(Uint8Array.from(Buffer.from(r.basis,'base64')).buffer,credentials):null
    const plan=reconcile(db,other,preview?null:r.choices,null,basis)
    if(preview)return {rows:[],groups:[],version:'',plan}
  }else if(['importFiles','removeMember','moveMember','makeFolder','removeFolder'].includes(r.op))selected=await importFiles(db,r)
  else if(r.op==='queue'){
    if(!r.changes?.length)throw Error('empty')
    for(const op of r.changes){
      if(op.op==='moves')moveRows(db,op.moves)
      else if(op.op==='metadata')metadata(db,op.metadata)
      else if(['group','edit','star','restore'].includes(op.op)){
        if(op.op==='star')op.row.desired=op.row.star
        change(db,op)
      }else throw Error('invalid')
    }
  }else if(r.op==='moves')moveRows(db,r.moves)
  else if(r.op==='batch'){
    const {entries,trash}=index(db)
    const ids=new Set(r.ids)
    if(!ids.size||[...ids].some(key=>!entries.has(key)||trash.has(key)))throw Error('invalid')
    for(const [key,item] of entries){
      if(trash.has(key)||ids.has(key))continue
      for(const value of item.fields.values()){
        for(const match of text(value).matchAll(/@i:([0-9a-f]{32})}/ig)){
          if(ids.has(match[1].toLowerCase()))throw Error('referenced')
        }
      }
    }
    db.createRecycleBin()
    const bin=db.getGroup(db.meta.recycleBinUuid)
    for(const key of ids){const item=entries.get(key);beforeMove(item);db.move(item,bin);item.times.update()}
  }else if(r.op!=='create')selected=change(db,r)
  const before=fingerprint(db)
  const blob=await db.save()
  if(blob.byteLength>64*1024*1024)throw Error('capacity')
  const verify=await k.Kdbx.load(blob,credentials)
  if(!isDeepStrictEqual(fingerprint(verify),before))throw Error('verification')
  const encoded=Buffer.from(blob).toString('base64')
  if(session){session.db=verify;session.blob=encoded}
  return {...view(verify),selected,blob:encoded}
}
function errorCode(e){return e.message==='path'?7:e.code==='InvalidKey'?2:e.message==='verification'?3:e.message==='referenced'?4:e.message==='unrelated'?5:e.message==='capacity'?6:1}
async function serve(){
  const lines=require('node:readline').createInterface({input:process.stdin,crlfDelay:Infinity})
  const session={}
  for await(const line of lines){
    let data
    try{data=Buffer.from(JSON.stringify(await request(JSON.parse(line),session)))}
    catch(e){data=Buffer.from([errorCode(e)])}
    const size=Buffer.alloc(4)
    size.writeUInt32LE(data.length)
    process.stdout.write(size)
    process.stdout.write(data)
  }
}
if(require.main===module && process.argv[2]==='session'){
  serve().catch(()=>process.exit(1))
}else if(require.main===module){
  Promise.resolve().then(()=>request(JSON.parse(fs.readFileSync(0,'utf8'))))
    .then(v=>process.stdout.write(JSON.stringify(v)))
    .catch(e=>{process.exitCode=e.code==='InvalidKey'?2:e.message==='verification'?3:e.message==='referenced'?4:e.message==='unrelated'?5:e.message==='capacity'?6:1})
}else module.exports=request
