const req=require('../../Worker/vault.cjs'),assert=require('node:assert/strict'),crypto=require('node:crypto')
async function test(){
 const password=crypto.randomUUID(),call=(op,db,args={})=>req({op,password,blob:db?.blob,...args})
 const root=await call('create'),parent=root.groups[0].id
 function item(name,s){
   const buf=Buffer.from(s)
   return {name,data:buf.toString('base64'),digest:crypto.createHash('sha256').update(buf).digest('hex')}
 }
 const base=await call('importFiles',root,{parent,name:'backup',files:[item('one/key','A'),item('two/key','B'),item('three','C')]})
 const id=base.selected,ids=[id],row=db=>db.rows.find(r=>r.id===id),find=(db,p)=>row(db).attachments.find(f=>f.name===p)
 assert.equal(base.rows.length,1);assert.equal(row(base).attachments.length,3)
 const edit=(db,...edits)=>call('importFiles',db,{ids,files:edits.map(([path,value])=>{
   const old=find(db,path)
   return {...item(path,value),replaceID:old?.id,previous:old?.digest}
 })})
 const del=(db,path)=>call('removeMember',db,{ids:[id,find(db,path).id],name:find(db,path).digest})
 const preview=async(a,b)=>(await call('mergePreview',a,{other:b.blob})).plan.conflicts
 const merge=(a,b,choices={})=>call('mergeApply',a,{other:b.blob,choices})
 const read=async db=>{
   const {contents}=await call('exportPackage',db,{ids})
   return Object.fromEntries(row(db).attachments.map(f=>[f.name,Buffer.from(contents[f.id],'base64').toString()]))
 }
 await assert.rejects(call('importFiles',base,{ids,files:[item('three','unapproved')]}))
 const a=await edit(base,['one/key','A2'],['left','L']),b=await edit(base,['two/key','B2'],['right','R'])
 assert.deepEqual(await preview(a,b),[])
 const both=await merge(a,b)
 const expected={'one/key':'A2','two/key':'B2',three:'C',left:'L',right:'R'}
 assert.deepEqual(await read(both),expected)
 assert.deepEqual(await read(await merge(b,a)),expected)
 assert.deepEqual(await read(await merge(both,a)),expected)
 console.log('PASS independent replacements and additions, nested paths, reverse and repeated merge')
 const d=await del(base,'one/key'),r=await merge(d,b)
 assert(!find(r,'one/key') && find(r,'two/key'))
 assert(!find(await merge(r,base),'one/key'))
 const clashes=await preview(d,a)
 assert.equal(clashes.length,1)
 await assert.rejects(merge(d,a))
 const chosen=await merge(d,a,{[clashes[0].id]:'local'})
 assert(!find(chosen,'one/key')&&find(chosen,'left'))
 assert.equal((await preview(chosen,a)).length,0)
 const c=await edit(base,['one/key','A3'],['two/key','B3'])
 const same=await preview(c,a)
 assert.equal(same.length,1)
 const mixed=await merge(c,a,{[same[0].id]:'remote'})
 assert.deepEqual(await read(mixed),{'one/key':'A2','two/key':'B3',three:'C',left:'L'})
 console.log('PASS tombstones, no stale resurrection, per-file conflict selection and replay')
 const f=await edit(base,['same','1']),g=await edit(base,['same','2'])
 assert.deepEqual(Object.values(await read(await merge(f,g))).sort(),['1','2','A','B','C'])
 const meta=await call('edit',base,{row:{...row(base),title:'Title',guarded:true}})
 const joined=await merge(meta,a)
 assert.equal(row(joined).title,'Title');assert(row(joined).guarded);assert(find(joined,'left'))
 console.log('PASS same-path additions retained, concurrent package info and file edits')
}
test().catch(e=>{console.error(e.stack.slice(0,600));process.exitCode=1})
