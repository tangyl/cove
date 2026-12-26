const req=require('../../Worker/vault.cjs'),fs=require('fs'),assert=require('node:assert/strict'),{spawnSync}=require('node:child_process')
const folder=fs.mkdtempSync(require('node:os').tmpdir()+'/cove-'),file=folder+'/test.kdbx'
const pw='Cove-Demo-42!',cli='/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli'
function check(d,p){
 fs.writeFileSync(file,Buffer.from(d.blob,'base64'),{mode:0o600})
 let s=spawnSync(cli,['export',file],{input:p+'\n'})
 assert.equal(s.status,0);return s.stdout.toString()
}
async function run(){
 let db=await req({op:'create',password:pw})
 const act=async(op,row,extra)=>db=await req({password:pw,blob:db.blob,op,row,...extra})
 const row={id:'',group:db.groups[0].id,user:'  lin  ',title:'登录',secret:'P<&>🔒',url:'https://example.org',links:['https://jira.example.org'],tags:['LDAP'],kind:'登录',notes:'\n  备注 ',otp:''}
 await act('edit',row)
 assert(check(db,pw).includes('KP2A_URL_1'))
 await act('group',null,{parent:row.group,name:'测试组'})
 await act('edit',{...db.rows[0],secret:'updated',group:db.selected})
 assert.equal(db.rows[0].history,1);assert.equal(db.rows[0].user,row.user)
 await act('star',db.rows[0]);assert(db.rows[0].star)
 await act('trash',db.rows[0]);assert(db.rows[0].bin)
 await act('restore',db.rows[0]);assert(!db.rows[0].bin)
 const source=db.rows[0]
 const ref='{REF:P@I:'+source.id.toUpperCase()+'}'
 await act('edit',{...row,secret:ref,user:'other',title:'Jira',links:[]})
 assert.equal(db.rows.find(r=>r.title==='Jira').ref,source.id)
 const sref=check(db,pw)
 assert(sref.includes(ref))
 await assert.rejects(act('trash',source),/referenced/)
 await act('edit',{...source,secret:'changed-once'})

 const xml2=check(db,pw)
 assert(xml2.includes('changed-once') && xml2.includes(ref))
 const damaged=Buffer.from(db.blob,'base64')
 damaged[damaged.length-12]^=1
 await assert.rejects(req({op:'open',password:pw,blob:damaged.toString('base64')}))
 console.log('References, trash guard and corrupted file checks passed')
 await assert.rejects(req({op:'open',password:'wrong',blob:db.blob}))
 console.log('KDBX4 roundtrip OK')
 const xml='<KeePassFile><Meta><DatabaseName>Cove</DatabaseName></Meta><Root><Group><Name>Cove</Name>'+Array.from({length:554},(_,i)=>'<Entry><UUID>'+require('crypto').randomBytes(16).toString('base64')+'</UUID><String><Key>Title</Key><Value>Demo'+i+'</Value></String><String><Key>Password</Key><Value>test</Value></String></Entry>').join('')+'</Group></Root></KeePassFile>'
 fs.unlinkSync(file)
 let s=spawnSync(cli,['import','-p','/dev/fd/3',file],{input:pw+'\n'+pw+'\n',stdio:['pipe','pipe','pipe',Buffer.from(xml)]})
 if(s.status!==0){fs.writeFileSync(folder+'/demo.xml',xml);s=spawnSync(cli,['import','-p',folder+'/demo.xml',file],{input:pw+'\n'+pw+'\n'})}
 assert.equal(s.status,0)
 db=await req({op:'open',password:pw,blob:fs.readFileSync(file).toString('base64')})
 db.blob=fs.readFileSync(file).toString('base64')
 assert.equal(db.rows.length,554)
 const sibling=await req({op:'edit',password:pw,blob:db.blob,row:{...db.rows[99],secret:'other-demo'}})
 await act('edit',{...db.rows[42],secret:'new-demo'})
 const plan=await req({op:'mergePreview',password:pw,blob:db.blob,other:sibling.blob})
 assert.equal(plan.plan.conflicts.length,0)
 db=await req({op:'mergeApply',password:pw,blob:db.blob,other:sibling.blob,choices:{}})
 assert(check(db,pw).includes('other-demo'))
 console.log('KDBX 3.1 concurrent merge OK')
 assert(check(db,pw).includes('new-demo'))
 assert.equal(db.rows.length,554)
 console.log('KDBX 3.1 554 entries OK')
 const base={...row,group:db.groups[0].id,links:[],url:'',secret:'',tags:[]}
 await act('edit',{...base,kind:'安全笔记',title:'Notebook',notes:'# Test markdown',guarded:true,pinned:true})
 await act('edit',{...base,kind:'服务器',title:'Demo SSH',secret:'test-only',server:{address:'lab.example.org',transport:'SSH',port:2222,environment:'测试环境',keyID:''}})
 const xml3=check(db,pw)
 assert(xml3.includes('lab.example.org') && xml3.includes('Cove Touch') && xml3.includes('# Test markdown'))
 console.log('KeePassXC notes and server fields OK')
 const credential={provider:'阿里云',environment:'测试环境',account:'test',region:'cn-hangzhou',identifier:'demo-id',token:'demo-token',expires:Math.floor(Date.now()/1000)+86400,rotate:Math.floor(Date.now()/1000)+7200,fields:[]}
 await act('edit',{...base,user:'',kind:'API Key',title:'Demo cloud',secret:'sample-secret',credential})
 const written=db.rows.find(e=>e.title==='Demo cloud')
 assert.deepEqual(written.credential,credential)
 const remote=await req({op:'edit',password:pw,blob:db.blob,row:{...written,secret:'next-secret',credential:{...credential,identifier:'next-id',token:'next-token'}}})
 const union=await req({op:'mergeApply',password:pw,blob:db.blob,other:remote.blob,choices:{}})
 const latest=union.rows.find(e=>e.title==='Demo cloud')
 assert.equal(latest.credential.identifier,'next-id');assert.equal(latest.credential.token,'next-token');assert.equal(latest.secret,'next-secret')
 const xml4=check(union,pw)
 assert(xml4.includes('next-id') && xml4.includes('next-secret') && xml4.includes('next-token'))
 console.log('KDBX 3.1 cloud pair, token, expiry, rotation and merge OK')
}
run().catch(e=>{console.error(e.stack.slice(0,600));process.exitCode=1}).finally(()=>fs.rmSync(folder,{recursive:true,force:true}))
