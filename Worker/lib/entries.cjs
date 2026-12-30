'use strict';
const k = require('./runtime.cjs')

const text=x=>x instanceof k.ProtectedValue?x.getText():x||''
const val=(e,key)=>text(e.fields.get(key))
const id=e=>Buffer.from(e.uuid.bytes).toString('hex')
const isLink=key=>/^KP2A_URL(?:_?\d+)?$/i.test(key)
function index(db){
  const entries=new Map, groups=new Map, names=[],trash=new Set
  function visit(g,path,bin){
    if(groups.has(id(g))) throw Error('duplicate')
    groups.set(id(g),g)
    bin=bin||g.uuid.equals(db.meta.recycleBinUuid)
    const name=path?path+' / '+g.name:g.name||'Cove'
    if(!bin)names.push({id:id(g),name})
    for(const e of g.entries){
      if(entries.has(id(e)))throw Error('duplicate')
      entries.set(id(e),e)
      if(bin)trash.add(id(e))
    }
    for(const sub of g.groups)visit(sub,g.parentGroup?name:'',bin)
  }
  for(const g of db.groups)visit(g,'',false)
  return {entries,groups,names,trash}
}
function toolFields(e){
  const raw=val(e,'Cove Tool')
  if(!raw)return {}
  try{
    const t=JSON.parse(raw)
    if(['alias','project','program','digest'].every(k=>typeof t[k]==='string'))return {tool:t}
  }catch{}
  return {}
}
function loginDomains(e){
  const raw=val(e,'Cove Login Domains')
  if(!raw)return undefined
  try{
    const d=JSON.parse(raw)
    if([d.include,d.exclude].every(a=>Array.isArray(a)&&a.every(x=>typeof x==='string')))return {include:d.include,exclude:d.exclude}
  }catch{}
}
function extra(e){
  const type=val(e,'Cove Type')
  if(type==='Kubernetes'){
    const raw=val(e,'Cove Kubernetes')
    // Keep unrecognized data intact. A broken profile must not lock the rest of the vault.
    return {kubePayload:raw||undefined}
  }
  if(type==='SSH 密钥')return {sshPublicKey:val(e,'Cove SSH Public Key')||undefined}
  if(type==='API Key'){
    const raw=val(e,'Cove Credential')
    const expires=e.times.expires && e.times.expiryTime?Math.floor(e.times.expiryTime.getTime()/1000):undefined
    if(!raw&&!expires)return {}
    const invalid={credential:{provider:'未知',environment:'',account:'',region:'',identifier:'',token:'',fields:[],expires}}
    try{
      const m=raw?JSON.parse(raw):{provider:'单密钥',environment:'未分类',account:'',region:'',names:[]}
      if(![m.provider,m.environment,m.account,m.region].every(v=>typeof v==='string')||!Array.isArray(m.names)||m.names.some(n=>typeof n!=='string'))return invalid
      return {credential:{provider:m.provider,environment:m.environment,account:m.account,region:m.region,expires,
        rotate:Number.isSafeInteger(m.rotate)?m.rotate:undefined,identifier:val(e,'Cove Access ID'),token:val(e,'Cove Security Token'),
        fields:m.names.map(name=>({name,value:val(e,'Cove Value · '+name),configuration:Array.isArray(m.settings)&&m.settings.includes(name)?true:undefined}))}}
    }catch{return invalid}
  }
  if(type==='安全笔记')return {guarded:val(e,'Cove Touch')==='Yes',pinned:val(e,'Cove Pin')==='Yes'}
  if(type!=='服务器')return {}
  const key=val(e,'Cove SSH Key').match(/^\{REF:T@I:([a-f0-9]{32})\}$/i)
  return {server:{address:val(e,'Cove Address'),transport:val(e,'Cove Protocol'),port:Number(val(e,'Cove Port'))||0,
      environment:val(e,'Cove Environment'),keyID:key?.[1].toLowerCase()||''}}
}

module.exports = { text, val, id, isLink, index, toolFields, loginDomains, extra }
