'use strict';
const { text, val, id, isLink, index, toolFields, loginDomains, extra } = require('./entries.cjs')
const { fileMetadata } = require('./attachments.cjs')

function view(db){
  const {entries,names,trash}=index(db)
  const rows=Array.from(entries.values(),e=>{
    const links=[...e.fields].filter(([key])=>isLink(key)).map(([,v])=>text(v))
    const password=val(e,'Password'),account=val(e,'UserName')
    const match=password.match(/^\{REF:P@I:([0-9a-f]{32})\}$/i)
    const target=match?.[1].toLowerCase()
    return {...fileMetadata(e),...extra(e),...toolFields(e),id:id(e),group:id(e.parentGroup),title:val(e,'Title'),user:account,secret:password,url:val(e,'URL'),notes:val(e,'Notes'),
      tags:e.tags||[],links,loginDomains:loginDomains(e),star:val(e,'Cove Favorite')==='Yes'||e.tags.includes('Favorite'),
      otp:val(e,'otp'),kind:val(e,'Cove Type')||'登录',bin:trash.has(id(e)),ref:target||'',history:e.history.length,
      changed:e.times.lastModTime?.toISOString()||'',expired:!!(e.times.expires&&e.times.expiryTime<new Date())}
  })
  return {rows,groups:names,version:db.header.versionMajor+'.'+db.header.versionMinor}
}
function fingerprint(db){
  const {entries,groups}=index(db)
  const fields=e=>[...e.fields].map(([key,v])=>[key,text(v)]).sort(([a],[b])=>a.localeCompare(b))
  const record=e=>[fields(e),[...e.binaries].map(([name,v])=>[name,v.hash]),e.tags||[]]
  return [[...groups.values()].map(g=>[id(g),g.name,g.parentGroup&&id(g.parentGroup)]),
    [...entries.values()].map(e=>[id(e),id(e.parentGroup),record(e),e.history.map(record)])]
}

module.exports = { view, fingerprint }
