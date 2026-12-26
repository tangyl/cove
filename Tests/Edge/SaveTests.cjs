const vm=require('node:vm'),assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto');
const read=file=>fs.readFileSync(path.resolve(__dirname,'../../Edge',file),'utf8');

const generate=vm.runInNewContext(read('forms.js')+'\nCoveForms.generate',{crypto:crypto.webcrypto});
const field=(minLength=-1,maxLength=-1)=>({minLength,maxLength});
for(const [limits,size] of [[[field()],24],[[field(32)],32],[[field(15,20),field(12,16)],16],[[field(64)],64]]){
  const samples=new Set();
  for(let i=0;i<40;i++){
    const value=generate(limits);
    assert.equal(value.length,size);
    for(const group of [/[A-Z]/,/[a-z]/,/[2-9]/,/[!@#$%+_-]/])assert(group.test(value));
    samples.add(value);
  }
  assert.equal(samples.size,40);
}
for(const limits of [[field(8,11)],[field(65)],[field(20),field(8,16)]]){
  assert.equal(generate(limits),null);
}
console.log('PASS generated password character groups, form length bounds and inconsistent limits');

const event=()=>({addListener(handler){this.fire=handler}});
const origin='https://example.test',url=origin+'/login?private=1',id=12;
const tab={id,url,active:true},extension='test',panel='chrome-extension://test/panel.html';
const sender={id:extension,frameId:0,documentId:'doc',tab,origin,url};
let current=tab;
const ports=[];
const runtime={
  id:extension,getURL:()=>panel,onMessage:event(),onInstalled:event(),
  connectNative(name){
    assert.equal(name,'local.cove.fill');
    const port={onMessage:event(),onDisconnect:event(),calls:[],closed:false,
      postMessage(value){this.calls.push({...value})},disconnect(){this.closed=true}};
    ports.push(port);return port;
  }
};
const chrome={runtime,tabs:{get:async()=>current,onRemoved:event()},
  action:{async setTitle(){},async setBadgeText(){},async setBadgeBackgroundColor(){}}};
vm.runInNewContext(read('worker.js'),{chrome,URL,TextEncoder,setTimeout,clearTimeout,importScripts(){}});
const nonce=crypto.randomUUID();
const payload={account:'demo',password:'fictional'};
const begin={task:'beginSave',nonce,...payload};
const submitted={task:'submitted',nonce};
const responses=[];
const send=(msg,from=sender)=>runtime.onMessage.fire({...msg},from,res=>responses.push({...res}));
const turn=()=>new Promise(resolve=>setImmediate(resolve));
(async()=>{
  send(begin,{...sender,id:'other'});
  assert.equal(responses.length,0);
  for(const change of [{frameId:1},{documentId:''},{origin:'https://other.test'},
      {tab:{...tab,active:false}},{url:origin},{origin:'http://example.test'}]){
    send(begin,{...sender,...change});
    assert.deepEqual(responses.pop(),{ok:false});
  }
  for(const change of [{password:''},{password:'x'.repeat(4097)},{account:'界'.repeat(171)},{nonce:'bad'}]){
    send({...begin,...change});assert.deepEqual(responses.pop(),{ok:false});
  }
  assert.equal(ports.length,0);
  current={...tab,pendingUrl:origin+'/redirect'};
  send(begin);await turn();
  assert.deepEqual(responses.pop(),{ok:false});
  assert(ports.at(-1).closed && !ports.at(-1).calls.length);
  current=tab;
  const ready={status:'ready',origin};
  async function start(){
    assert.equal(send(begin),true);
    await turn();
    const port=ports.at(-1);
    assert.deepEqual(port.calls,[{action:'save',origin,...payload}]);
    return port;
  }
  let port=await start();
  send(submitted);
  assert.equal(port.calls.length,1);
  await port.onMessage.fire({...ready,origin:'https://other.test'});
  assert.deepEqual(responses.pop(),{ok:false});assert(port.closed);
  port=await start();
  send({task:'dirty',nonce});
  assert.deepEqual(responses.pop(),{ok:false});assert(port.closed);
  port=await start();
  current={...tab,url:origin+'/changed'};
  await port.onMessage.fire(ready);
  assert.deepEqual(responses.pop(),{ok:false});assert(port.closed);
  current=tab;
  port=await start();
  await port.onMessage.fire(ready);
  assert.deepEqual(responses.pop(),{ok:true});
  send(begin);assert.deepEqual(responses.pop(),{ok:false});
  send({...submitted,nonce:crypto.randomUUID()});
  for(const change of [{frameId:1},{documentId:'stale'},{origin:'https://other.test'}])
    send(submitted,{...sender,...change});
  send({task:'confirm',id,origin},{id:extension,url:panel});
  await turn();
  assert(responses.pop().error);
  assert.equal(port.calls.length,1);
  send(submitted);send(submitted);
  assert.deepEqual(port.calls.slice(1),[{action:'confirm',origin}]);
  await port.onMessage.fire({status:'saved'});
  assert(port.closed && !responses.length);
  console.log('PASS saving only from active top document, single confirmation, rejection on navigation, cancellation or wrong nonce');
})().catch(err=>{console.error(err);process.exitCode=1});
