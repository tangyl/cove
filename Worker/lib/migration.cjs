'use strict'
const {isDeepStrictEqual}=require('node:util')
const {createHash}=require('node:crypto')
const k=require('./runtime.cjs')
const {view}=require('./view.cjs')

function requireValid(ok){if(!ok)throw Error('verification')}
const profile=db=>{
  const p=db.header.kdfParameters
  return {memory:Math.max(64*1024*1024,p?.get('M')?.value||0),
    iterations:Math.max(5,p?.get('I')?.value||0),parallelism:p?.get('P')||1}
}
function configure41(db){
  // Keep higher Argon2 costs from a 4.0 vault. setKdf generates fresh parameters.
  const cost=profile(db)
  db.setVersion(4)
  db.header.versionMinor=1
  db.header.dataCipherUuid=new k.KdbxUuid(k.Consts.CipherId.Aes)
  db.setKdf(k.Consts.KdfId.Argon2id)
  const p=db.header.kdfParameters,t=k.VarDictionary.ValueType
  p.set('M',t.UInt64,new k.Int64(cost.memory))
  p.set('I',t.UInt64,new k.Int64(cost.iterations))
  p.set('P',t.UInt32,cost.parallelism)
  return cost
}
function check41(db,cost){
  const h=db.header,p=h.kdfParameters
  requireValid(h.versionMajor===4 && h.versionMinor===1 && h.dataCipherUuid.id===k.Consts.CipherId.Aes &&
    Buffer.from(p.get('$UUID')).toString('base64')===k.Consts.KdfId.Argon2id && p.get('V')===19 &&
    p.get('M').value===cost.memory && p.get('I').value===cost.iterations && p.get('P')===cost.parallelism)
}

// Compare both decrypted XML trees in memory, before reducing anything to Cove
// rows. Attribute protection, history, references and unknown extension data
// matter even when the UI doesn't display them. Never log or persist the proof.
const dates=new Set(['DatabaseNameChanged','DatabaseDescriptionChanged','DefaultUserNameChanged',
  'MasterKeyChanged','RecycleBinChanged','EntryTemplatesGroupChanged','CreationTime','LastModificationTime',
  'LastAccessTime','ExpiryTime','LocationChanged','DeletionTime'])
const booleans=new Set(['EnableAutoType','EnableSearching','RecycleBinEnabled','ProtectTitle',
  'ProtectUserName','ProtectPassword','ProtectURL','ProtectNotes','Enabled','Expires','IsExpanded','QualityCheck'])
const attributes=new Set(Object.values(k.XmlNames.Attr))
function proof(db){
  const ids=new Set()
  function walk(node,parent){
    const tag=node.tagName
    if(parent==='Meta' && ['Generator','SettingsChanged','HeaderHash'].includes(tag))return
    if(parent==='Meta' && tag==='Binaries'){
      // 3.1 stores the pool in XML. Reject unresolved or duplicate IDs before
      // comparing the decoded payloads with the 4.x inner header.
      const seen=new Set()
      for(let child=node.firstChild;child;child=child.nextSibling){
        if(child.nodeType!==1)continue
        const ref=child.getAttribute('ID')
        requireValid(child.tagName==='Binary' && ref && !seen.has(ref) && db.binaries.getByRef({ref}))
        seen.add(ref)
      }
      return
    }
    for(const attr of Array.from(node.attributes)){
      requireValid(attributes.has(attr.name) && tag==='Value')
    }
    const children=new Map()
    for(let child=node.firstChild;child;child=child.nextSibling){
      if(child.nodeType!==1)continue
      const value=walk(child,tag)
      if(value===undefined)continue
      if(!children.has(child.tagName))children.set(child.tagName,[])
      children.get(child.tagName).push(value)
    }
    if(tag==='Group' || (tag==='Entry' && parent!=='History')){
      const uuid=children.get('UUID')?.[0]
      requireValid(uuid && !ids.has(uuid))
      ids.add(uuid)
    }
    if(children.size)return children
    if(node.hasAttribute('Ref')){
      const bin=db.binaries.getByRef({ref:node.getAttribute('Ref')})
      requireValid(parent==='Binary' && bin)
      return ['ref',bin.hash,bin.value instanceof k.ProtectedValue]
    }
    if(node.protectedValue){
      const bytes=node.protectedValue.getBinary()
      try{return ['protected',createHash('sha256').update(bytes).digest('hex')]}
      finally{bytes.fill(0)}
    }
    const value=node.textContent
    if(!value || node.firstChild?.nodeType===1 || /^\s+$/.test(value) && !['Key','Value','Name','Notes','DatabaseName','DatabaseDescription','DefaultUserName'].includes(tag))return
    if(dates.has(tag))return k.XmlUtils.getDate(node).getTime()
    if(booleans.has(tag))return value.toLowerCase()
    if(tag==='Tags')return k.XmlUtils.getTags(node)
    return value
  }
  const content=walk(db.xml.documentElement,'')
  const binaries=db.binaries.getAllWithHashes().map(b=>[b.hash,b.value instanceof k.ProtectedValue]).sort()
  const header=new k.BinaryStream()
  db.header.publicCustomData?.write(header)
  return {content,binaries,publicData:header.getWrittenBytes()}
}
async function migrate(r,credentials){
  const decode=s=>Uint8Array.from(Buffer.from(s,'base64')).buffer
  const load=bytes=>k.Kdbx.load(bytes,credentials,{preserveXml:true})
  const db=await load(decode(r.blob))
  const legacy=d=>(d.versionMajor===3 && d.versionMinor===1) || (d.versionMajor===4 && d.versionMinor===0)
  const before=proof(db)
  let bytes,verified
  if(r.op==='upgrade41'){
    requireValid(legacy(db))
    const cost=configure41(db)
    bytes=await db.save()
    if(bytes.byteLength>64*1024*1024)throw Error('capacity')
    verified=await load(bytes)
    check41(verified,cost)
  }else{
    requireValid(r.op==='rollback41' && r.other)
    bytes=decode(r.other)
    verified=await load(bytes)
    requireValid(legacy(verified))
    check41(db,profile(verified))
  }
  requireValid(isDeepStrictEqual(before,proof(verified)))
  const result=view(verified)
  return {...result,blob:Buffer.from(bytes).toString('base64'),checked:result.rows.length,
    migration:{revisions:result.rows.reduce((sum,e)=>sum+e.history,0),binaries:before.binaries.length}}
}
module.exports={configure41,migrate}
