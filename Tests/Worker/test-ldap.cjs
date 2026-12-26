const req=require('../../Worker/vault.cjs'),assert=require('node:assert/strict')
async function run(){
 const password='Synthetic-'+Date.now()
 const call=(op,db,options)=>req({op,password,blob:db?.blob,...options})
 const blank=await call('create')
 const row={group:blank.groups[0].id,title:'LDAP',user:'demo',secret:'synthetic',url:'https://login.example.org',notes:'',otp:'',kind:'登录',tags:[],links:['https://id.example.net']}
 const base=await call('edit',blank,{row})
 const loginDomains={include:['*.example.org','*.example.net'],exclude:['demo.example.org']}
 const saved=await call('queue',base,{changes:[{op:'edit',row:{...base.rows[0],loginDomains}}]})
 const loaded=await call('open',saved)
 assert.deepEqual(loaded.rows[0].loginDomains,loginDomains)
 assert.deepEqual(loaded.rows[0].links,row.links)
 const merged=await call('mergeApply',base,{other:saved.blob,choices:{}})
 assert.deepEqual(merged.rows[0].loginDomains,loginDomains)
 const changed=await call('edit',merged,{row:{...merged.rows[0],secret:'rotated'}})
 assert.deepEqual(changed.rows[0].loginDomains,loginDomains)
 const removed=await call('edit',changed,{row:{...changed.rows[0],loginDomains:undefined}})
 assert.equal(removed.rows[0].loginDomains,undefined)
 assert.equal(removed.rows[0].secret,'rotated')
 console.log('PASS KDBX wildcard rules, queue, reopen, merge, password change, removal, exact links preserved')
}
run().catch(e=>{console.error(e);process.exitCode=1})
