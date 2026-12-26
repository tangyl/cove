const req=require('../../Worker/vault.cjs'),assert=require('node:assert/strict'),{spawnSync}=require('node:child_process'),fs=require('node:fs')
async function run(){
 const password='Synthetic-merge-'+Date.now()
 const call=(op,db,options)=>req({op,password,blob:db?.blob,...options})
 let root=await call('create')
 const row={group:root.groups[0].id,title:'same name',user:'demo',secret:'init',url:'',notes:'',otp:'',kind:'登录',tags:[],links:[]}
 const edit=(db,row)=>call('edit',db,{row})
 root=await edit(root,row);root=await edit(root,{...row,user:'second'})
 const [one,two]=root.rows
 let a=await edit(root,{...one,secret:'first'})
 let b=await edit(root,{...two,secret:'second'})
 b=await call('group',b,{parent:row.group,name:'mobile'})
 b=await edit(b,{...row,title:'New',group:b.selected})
 const preview=(db,copy)=>call('mergePreview',db,{other:copy.blob})
 const merge=(db,copy,choices={})=>call('mergeApply',db,{other:copy.blob,choices})
 let plan=(await preview(a,b)).plan
 assert.equal(plan.conflicts.length,0);assert.equal(plan.added,1);assert.equal(plan.updated,1)
 let union=await merge(a,b)
 assert.equal(union.rows.length,3)
 assert.equal(union.rows.find(x=>x.id===one.id).secret,'first')
 assert.equal(union.rows.find(x=>x.id===two.id).secret,'second')
 assert(!JSON.stringify(plan).includes('second'))
 console.log('PASS independent edits, same title, new group, new entry')
 const c=await edit(root,{...one,secret:'concurrent'})
 plan=(await preview(a,c)).plan
 assert.equal(plan.conflicts.length,1);assert(!JSON.stringify(plan).includes('concurrent'))
 await assert.rejects(merge(a,c))
 const keep=await merge(a,c,{[one.id]:'local'})
 assert.equal(keep.rows[0].secret,'first')
 const replace=await merge(a,c,{[one.id]:'remote'})
 assert.equal(replace.rows.find(x=>x.id===one.id).secret,'concurrent')
 assert(replace.rows.find(x=>x.id===one.id).history>=2)
 const trash=await call('moves',root,{moves:{[one.id]:''}})
 assert.equal((await preview(a,trash)).plan.conflicts.length,1)
 const gone=await merge(a,trash,{[one.id]:'remote'})
 assert(gone.rows.find(x=>x.id===one.id).bin)
 const unrelated=await call('create')
 await assert.rejects(preview(a,unrelated),/unrelated/)
 const temp=fs.mkdtempSync(require('node:os').tmpdir()+'/cove-merge-')
 try{
  const file=temp+'/merged.kdbx'
  fs.writeFileSync(file,Buffer.from(replace.blob,'base64'),{mode:0o600})
  const xml=spawnSync('/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli',['export',file],{input:password+'\n'})
  assert.equal(xml.status,0);assert(xml.stdout.includes('concurrent')&&xml.stdout.includes('first'))
 }finally{fs.rmSync(temp,{recursive:true,force:true})}
 console.log('PASS concurrent passwords, history, recycle conflict, wrong database refused, KeePassXC readback')
}
run().catch(e=>{console.error(e.stack.slice(0,600));process.exitCode=1})
