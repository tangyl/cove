const vm=require("node:vm"),assert=require("node:assert/strict"),fs=require("node:fs");
const edge = require("node:path").resolve(__dirname, "../../Edge");
const origin="https://example.test", sample={account:"sample",password:"dummy-pass"};
class Field {
  constructor(type){this.type=type;this.isConnected=true;this.autocomplete="";this.form=form}
  set value(x){this.v=x}
  getClientRects(){return [1]}
  checkVisibility(){return true}
  compareDocumentPosition(){return 4}
  dispatchEvent(){}
}
const form={querySelector(){return null},action:origin+"/login",method:"post",hasAttribute(){return true}};
const user=new Field("email"),pw=new Field("password");
let fields=[user,pw];
const ctx={location:{origin,protocol:"https:",href:origin},self:1,top:1,Node:{DOCUMENT_POSITION_FOLLOWING:4},HTMLInputElement:Field,Event,URL,document:{visibilityState:"visible",querySelectorAll(){return fields}},chrome:{tabs:{onRemoved:{addListener(){}}},runtime:{onMessage:{addListener(){}},onInstalled:{addListener(){}}},action:{onClicked:{addListener(){}}}}};
ctx.importScripts=name=>vm.runInNewContext(fs.readFileSync(edge+"/"+name,"utf8"),ctx);
vm.runInNewContext(fs.readFileSync(edge+"/worker.js","utf8"),ctx);
assert(ctx.fill(origin,null));assert.equal(pw.v,undefined);
assert(ctx.fill(origin,sample));assert.equal(pw.v,sample.password);assert.equal(user.v,sample.account);
assert(!ctx.fill(origin+".invalid",sample));
form.action="https://another.test";assert(!ctx.fill(origin,sample));form.action=origin;
ctx.self=2;assert(!ctx.fill(origin,sample));ctx.self=1;
pw.autocomplete="new-password";assert(!ctx.fill(origin,sample));pw.autocomplete="";
fields.push(new Field("password"));assert(!ctx.fill(origin,sample));
console.log("PASS simulated login, no fill on mismatch, frame, cross-origin form, new password, multiple fields")
fields=[user,pw];form.querySelector=()=>null;form.addEventListener=()=>{};
ctx.AbortController=AbortController;ctx.setTimeout=()=>{};
Field.prototype.addEventListener=()=>{};
pw.autocomplete='new-password';
assert(ctx.provision(origin,null,null));assert(ctx.provision(origin,sample,"test"));
assert.equal(pw.v,sample.password);
form.method="get";assert(!ctx.provision(origin,sample,"test"));
form.method="post";form.action="https://mismatch.test";
assert(!ctx.provision(origin,sample,"test"));
form.action=origin;pw.autocomplete="current-password";
assert(!ctx.provision(origin,sample,"test"));
console.log("PASS user initiated provisioning, GET refused, cross-origin refused, current-password excluded")

form.action=origin;form.method="post";pw.autocomplete="current-password";
assert.equal(ctx.fill(origin,null,'locate').user,user);
assert.equal(ctx.fill(origin,null,'inline'),false);
ctx.coveTarget={user,pw,form};
assert.equal(ctx.fill(origin,null,'inline'),true);
const changed=new Field("password");
fields=[user,changed];
assert.equal(ctx.fill(origin,sample,'inline'),false);
assert.equal(changed.v,undefined);
console.log("PASS inline target required, changed password field refused");

async function popup(url,waiting=false,changed=false){
  const elements={},sent=[],tab={id:1,url,active:true}
  const element=()=>({children:[],append(x){this.children.push(x)},replaceChildren(){this.children=[]}})
  const document={createElement:element,getElementById:id=>elements[id]??=element()}
  const chrome={tabs:{query:async()=>[tab],get:async()=>changed?{...tab,url:origin+'/changed'}:tab},
    runtime:{sendMessage:async()=>({waiting}),sendNativeMessage:async(host,msg)=>{
      if(msg.origin!=='ping')sent.push(JSON.parse(JSON.stringify(msg)))
      if(msg.action==='accounts')return {total:'2',accounts:JSON.stringify(['a','b'].map(choice=>({choice,title:'sample',user:choice,match:'泛域名'})))}
      return {status:'located'}
    }}}
  await vm.runInNewContext(fs.readFileSync(edge+"/panel.js",'utf8'),{document,chrome,URL,window:{close(){}},clearTimeout(){},setTimeout(){}})
  if(sent.length){
    assert.equal(sent.length,1)
    assert.equal(elements.accounts.children.length,2)
    await elements.accounts.children[1].onclick()
    await elements.locate.onclick()
  }
  return sent
}
;(async()=>{
  const url=origin+'/secret?token=private'
  assert.deepEqual(await popup(url),[{origin,action:'accounts',offset:'0'},{origin,action:'editAccount',choice:'b'},{origin,action:'locate'}])
  assert.deepEqual(await popup('http://example.test'),[])
  assert.deepEqual(await popup(url,true),[])
  assert.deepEqual(await popup(url,false,true),[])
  console.log("PASS popup list, edit second, origin only, no stale tab or pending save")
})().catch(e=>{console.error(e);process.exitCode=1})
