'use strict';
const { isDeepStrictEqual } = require('node:util')
const k = require('./runtime.cjs')
const { text, val, id, isLink, index, toolFields, loginDomains, extra } = require('./entries.cjs')
const { fileKind, stampFile, beforeMove, broken } = require('./attachments.cjs')

function change(db,r){
  const {entries,groups,names,trash}=index(db)
  const row=r.row
  function assign(obj){
    if(r.newID){
      if(!/^[0-9a-f]{32}$/.test(r.newID)||entries.has(r.newID)||groups.has(r.newID))throw Error('invalid')
      obj.uuid=new k.KdbxUuid(Buffer.from(r.newID,'hex').toString('base64'))
    }
    return obj
  }
  const valid=g=>names.some(a=>a.id===g)
  if(r.op==='group'){
    if(!r.name?.trim()||!valid(r.parent)) throw Error('group')
    const parent=groups.get(r.parent)
    if(parent.groups.some(g=>g.name===r.name))throw Error('duplicate')
    return id(assign(db.createGroup(parent,r.name)))
  }
  let e=entries.get(row.id)
  if(!e && (row.id||r.op!=='edit'))throw Error('missing')
  if(broken(e))throw Error("invalid")
  if(e&&fileKind(e)&&r.op!=='edit')beforeMove(e)
  if(r.op==='trash'){
    if([...entries.values()].some(x=>!trash.has(id(x))&&[...x.fields.values()].some(v=>text(v).toLowerCase().includes('@i:'+row.id+'}'))))throw Error('referenced')
    db.createRecycleBin()
    db.move(e,db.getGroup(db.meta.recycleBinUuid))
  }else if(r.op==='restore'){
    const prev=e.previousParentGroup
    db.move(e,prev&&valid(Buffer.from(prev.bytes).toString('hex'))?db.getGroup(prev):db.getDefaultGroup())
  }else if(r.op==='star'){
    const yes=val(e,'Cove Favorite')==='Yes'||e.tags.includes('Favorite')
    e.fields.delete('Cove Favorite')
    e.tags=e.tags.filter(t=>t!=='Favorite')
    if(row.desired ?? !yes)e.tags.push('Favorite')
  }else if(r.op==='edit'){
    if((row.kind==='文件')!==!!(e&&fileKind(e)))throw Error('invalid')
    if(!valid(row.group)||!row.title.trim())throw Error('invalid')
    const group=groups.get(row.group)
    if(!e)e=assign(db.createEntry(group))
    else {
      e.pushHistory()
      if(group!==e.parentGroup)db.move(e,group)
    }
    function set(key,v,protect=false){
      if(val(e,key)===v)return
      e.fields.set(key,protect||e.fields.get(key) instanceof k.ProtectedValue?k.ProtectedValue.fromString(v):v)
    }
    for(const [key,v] of Object.entries({Title:row.title,UserName:row.user,Password:row.secret,URL:row.url,Notes:row.notes,otp:row.otp})){
      set(key,v,key==='Password'||key==='otp'||(key==='Notes'&&['安全笔记','文件'].includes(row.kind)))
    }
    if(row.kind!=='登录'||e.fields.has('Cove Type'))set('Cove Type',row.kind)
    if(row.kind==='API Key'&&row.credential){
      const c=row.credential
      if(!Array.isArray(c.fields)||c.provider==='未知')throw Error('invalid')
      const names=c.fields.map(f=>f.name)
      if(new Set(names).size!==names.length)throw Error('invalid')
      const old=extra(e).credential
      if(old?.provider==='未知')throw Error('invalid')
      for(const field of old?.fields||[])e.fields.delete('Cove Value · '+field.name)
      for(const field of c.fields){
        const key='Cove Value · '+field.name
        if(e.fields.has(key))throw Error('invalid')
        set(key,field.value,true)
      }
      for(const [key,v] of [['Cove Access ID',c.identifier],['Cove Security Token',c.token]]){
        if(!v)e.fields.delete(key)
        else e.fields.set(key,k.ProtectedValue.fromString(v))
      }
      set('Cove Credential',JSON.stringify({provider:c.provider,environment:c.environment,account:c.account,region:c.region,names,settings:c.fields.filter(f=>f.configuration===true).map(f=>f.name),rotate:c.rotate}),true)
      e.times.expires=c.expires!=null
      if(e.times.expires){
        if(!Number.isSafeInteger(c.expires))throw Error('invalid')
        e.times.expiryTime=new Date(c.expires*1000)
      }
    }
    if(row.kind==='Kubernetes'){
      if(!row.kubePayload || row.secret || typeof row.kubePayload!=='string')throw Error('invalid')
      set('Cove Kubernetes',row.kubePayload,true)
    }else if(val(e,'Cove Kubernetes'))throw Error('invalid')
    if(row.kind==='SSH 密钥' && row.sshPublicKey){
      if(typeof row.sshPublicKey!=='string'||/[\r\n\0]/.test(row.sshPublicKey))throw Error('invalid')
      set('Cove SSH Public Key',row.sshPublicKey,true)
    }else if(val(e,'Cove SSH Public Key'))e.fields.delete('Cove SSH Public Key')
    if(row.kind==='服务器'){
      const s=row.server
      if(!s?.address || !Number.isInteger(s.port)||s.port<1||s.port>65535)throw Error('invalid')
      if(s.keyID && (!['SSH','SFTP'].includes(s.transport)||!entries.has(s.keyID)||trash.has(s.keyID)||val(entries.get(s.keyID),'Cove Type')!=='SSH 密钥'))throw Error('invalid')
      set('Cove Address',s.address);set('Cove Protocol',s.transport);set('Cove Port',String(s.port))
      set('Cove Environment',s.environment);set('Cove SSH Key',s.keyID?'{REF:T@I:'+s.keyID.toUpperCase()+'}':'')
    }
    if(row.kind==='文件'){
      if(row.accountID){
        const account=entries.get(row.accountID)
        if(!account||trash.has(row.accountID)||!['登录','API Key','SSH 密钥','服务器'].includes(val(account,'Cove Type')||'登录'))throw Error('invalid')
        set('Cove Linked Account',row.accountID,true)
      }else e.fields.delete('Cove Linked Account')
      set('Cove Touch',row.guarded?'Yes':'No')
    }
    if(row.kind==='安全笔记'){
      set('Cove Touch',row.guarded?'Yes':'No');set('Cove Pin',row.pinned?'Yes':'No')
    }
    if(row.tool)set('Cove Tool',JSON.stringify(row.tool),true)
    else if(e.fields.has('Cove Tool')&&toolFields(e).tool)e.fields.delete('Cove Tool')
    if(row.kind==='登录' && row.loginDomains)set('Cove Login Domains',JSON.stringify({include:row.loginDomains.include,exclude:row.loginDomains.exclude}),true)
    else if(loginDomains(e))e.fields.delete('Cove Login Domains')
    const keys=[...e.fields.keys()].filter(isLink)
    if(!isDeepStrictEqual(keys.map(key=>val(e,key)),row.links)){
      for(const key of keys)e.fields.delete(key)
      row.links.forEach((url,i)=>set('KP2A_URL_'+(i+1),url))
    }
    stampFile(e)
    e.tags=[...new Set(row.tags)]
    if(row.star&&!e.tags.includes('Favorite'))e.tags.push('Favorite')
  }else throw Error('invalid')
  e.times.update()
  return id(e)
}
function metadata(db,changes){
  if(!Array.isArray(changes)||!changes.length)throw Error('invalid')
  const {entries,groups,names,trash}=index(db)
  const allowed=new Set(names.map(g=>g.id)),seen=new Set()
  for(const {id:key,group,tags,star} of changes){
    const e=entries.get(key)
    if(!e||seen.has(key)||trash.has(key)||broken(e)||!allowed.has(group)||!Array.isArray(tags)
      ||tags.some(t=>typeof t!=='string')||typeof star!=='boolean')throw Error('invalid')
    seen.add(key)
    e.pushHistory()
    if(fileKind(e))stampFile(e)
    e.fields.delete('Cove Favorite')
    e.tags=[...new Set(tags.filter(t=>t!=='Favorite'))]
    if(star)e.tags.push('Favorite')
    if(e.parentGroup!==groups.get(group))db.move(e,groups.get(group))
    e.times.update()
  }
}
function moveRows(db,destinations){
    const {entries,groups,names,trash}=index(db)
    const moves=Object.entries(destinations)
    if(!moves.length)throw Error('invalid')
    const removed=new Set()
    for(const [key,dest] of moves){
      if(!entries.has(key)||typeof dest!=='string')throw Error('invalid')
      if(dest){
        if(!trash.has(key)||!names.some(g=>g.id===dest))throw Error('invalid')
        trash.delete(key)
      }else{
        if(trash.has(key))throw Error('invalid')
        trash.add(key);removed.add(key)
      }
    }
    for(const [key,item] of entries){
      if(trash.has(key))continue
      for(const value of item.fields.values()){
        for(const match of text(value).matchAll(/@i:([0-9a-f]{32})}/ig)){
          const target=match[1].toLowerCase()
          if(removed.has(target)||(destinations[key]&&trash.has(target)))throw Error('referenced')
        }
      }
    }
    if(removed.size)db.createRecycleBin()
    for(const [key,dest] of moves){
      const item=entries.get(key)
      beforeMove(item)
      db.move(item,dest?groups.get(dest):db.getGroup(db.meta.recycleBinUuid))
      item.times.update()
    }
  }

module.exports = { change, metadata, moveRows }
