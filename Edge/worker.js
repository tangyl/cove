importScripts('login.js');
async function status(tabId,text,title){
  await chrome.action.setTitle({tabId,title});
  await chrome.action.setBadgeBackgroundColor({tabId,color:text==='OK'?'#097960':'#985224'});
  await chrome.action.setBadgeText({tabId,text});
}
async function existing(tab,doc) {
  const tabId = tab.id;
  try {
    const url = new URL(tab.url || 'edge://extensions');
    if(url.protocol === 'edge:' || url.protocol === 'chrome:'){
      const ping = await chrome.runtime.sendNativeMessage('local.cove.fill',{origin:'ping'});
      if(ping?.status !== 'ok' || ping.backend !== 'KDBX') throw Error();
      return status(tabId,'OK','Cove 本机连接正常，请在 HTTPS 登录页点击填充');
    }
    if(url.protocol !== 'https:' || url.username || url.password) throw Error();
    const origin = url.origin;
    const [check] = await chrome.scripting.executeScript({target:doc?{tabId,documentIds:[doc]}:{tabId},func:fill,args:[origin,null,doc?'inline':null]});
    if (!check?.result || !check.documentId || (doc && check.documentId!==doc)) return status(tabId,'—','请打开单个可见密码框的同源 HTTPS 登录页');
    await status(tabId,'…','正在等待本机验证和账号确认');
    const response = await chrome.runtime.sendNativeMessage('local.cove.fill',{origin});
    if(response.error) return status(tabId,'!',response.error);
    if(response.origin !== origin || typeof response.password !== 'string') throw Error();
    const current = await chrome.tabs.get(tabId);
    if (!current.active || current.url !== tab.url) throw Error();
    const [result] = await chrome.scripting.executeScript({
      target:{tabId,documentIds:[check.documentId]},func:fill,args:[origin,response,doc?'inline':null]
    });
    if(!result?.result) throw Error();
    await status(tabId,'OK','已填充，未提交');
    return true;
  } catch {
    await status(tabId,'!','无法填充，请检查本机连接、HTTPS 网址或页面是否改变').catch(()=>{});
  }
}

chrome.runtime.onInstalled.addListener(async () => {
  let title = 'Cove · KDBX 已连接';
  try {
    const result = await chrome.runtime.sendNativeMessage('local.cove.fill',{origin:'ping'});
    if(result?.status !== 'ok'||result.backend!=='KDBX') title = 'Cove · 请打开新版应用';
  } catch(e) {title = 'Cove · 连接自检失败 '+e.message}
  await chrome.action.setTitle({title});
});

// Only injects values supplied by Cove. Never reads a password field.
function provision(origin,entry,nonce) {
  if (location.origin!==origin || self!==top || location.protocol!=='https:' || document.visibilityState!=='visible') return false;
  const inputs=[...document.querySelectorAll('input')].filter(el=>!el.readOnly&&!el.disabled&&el.checkVisibility({opacityProperty:true,visibilityProperty:true})&&el.getClientRects().length);
  const pw=inputs.filter(i=>i.type==='password');
  const next=pw.filter(i=>i.autocomplete==='new-password');
  const targets=next.length?next:pw.filter(i=>i.autocomplete!=='current-password');
  if(!targets.length||targets.length>2||(!next.length&&pw.length>2)) return false;
  const form=targets[0].form;
  const safe=()=>targets.every(i=>i.isConnected&&i.type==='password'&&i.form===form&&i.checkVisibility({opacityProperty:true,visibilityProperty:true})) &&
    (!form || (new URL(form.action,location.href).origin===origin&&form.method==='post' &&
      !form.querySelector('[formaction],[formmethod]')));
  if(!safe())return false;
  if(!entry)return true;
  const set=(el,val)=>{
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(el,val);
    for (const type of ['input','change'])el.dispatchEvent(new Event(type,{bubbles:true}));
  };
  const user=inputs.find(el=>el.form===form&&['email','text','tel'].includes(el.type)&&
    (el.autocomplete==='username'||el.type==='email'));
  if(user)set(user,entry.account);
  for(const el of targets){if(!safe())return false;set(el,entry.password)}
  const controller=new AbortController();
  const send=task=>{
    controller.abort();
    chrome.runtime.sendMessage({task,nonce}).catch(()=>{});
  };
  for(const el of [...targets,...(user?[user]:[])]){
    el.addEventListener('input',()=>send('dirty'),{signal:controller.signal});
  }
  if(form)form.addEventListener('submit',e=>{
    if(e.isTrusted&&safe())send('submitted');
  },{capture:true,signal:controller.signal});
  setTimeout(()=>controller.abort(),180000);
  return true;
}
const pending=new Map(), filling=new Set();
function stop(id,text,ok=false){
  const item=pending.get(id);
  if(!item)return;
  clearTimeout(item.timer);
  pending.delete(id);
  item.cancel?.();
  item.port.disconnect();
  status(id,ok?'OK':'!',text).catch(()=>{});
}
function finish(id){
  const p=pending.get(id);
  if(!p?.ready)return;
  p.ready=false;
  p.sent=true;
  clearTimeout(p.timer);
  p.port.postMessage({origin:p.origin,action:'confirm'});
}
async function prepare(tab){
  const tabId=tab.id;
  const origin=new URL(tab.url).origin;
  const [first]=await chrome.scripting.executeScript({target:{tabId},func:provision,args:[origin,null,null]});
  if(!first?.result||!first.documentId)return status(tabId,'—','需要可见的新密码框和同源 HTTPS 表单');
  if(pending.has(tabId))return;
  const port=chrome.runtime.connectNative('local.cove.fill');
  const item={port,origin,doc:first.documentId,nonce:crypto.randomUUID(),ready:false};
  pending.set(tabId,item);
  port.onDisconnect.addListener(()=>{
    if(pending.get(tabId)===item){pending.delete(tabId);status(tabId,'!','已取消、超时或本机连接中断').catch(()=>{});}
  });
  port.onMessage.addListener(async result=>{
    if(pending.get(tabId)!==item)return;
    try{
      if(result.error||result.status)return stop(tabId,result.error||result.status,!!result.status);
      const current=await chrome.tabs.get(tabId);
      if(!current.active||current.url!==tab.url||result.origin!==origin||typeof result.password!=='string')throw Error();
      const [filled]=await chrome.scripting.executeScript({target:{tabId,documentIds:[item.doc]},func:provision,args:[origin,result,item.nonce]});
      if(!filled?.result)throw Error();
      item.ready=true;
      await status(tabId,'…','已填入，请提交后确认保存。若没有提示，请再次点击 Cove');
    }catch{stop(tabId,'页面变化，已取消保存');}
  });
  port.postMessage({origin,action:'prepare'});
}
// A short, document-bound connection. Retain only the peer and nonce while
// the originating form resumes, never cache credentials in extension storage.
function beginSave(msg,sender,respond) {
  const id=sender.tab.id, origin=sender.origin;
  if (sender.frameId!==0 || !sender.documentId || !origin?.startsWith('https://') ||
      !sender.tab.active || sender.tab.url!==sender.url || pending.has(id) || filling.has(id) ||
      typeof msg.nonce!=='string' || !/^[0-9a-f-]{36}$/i.test(msg.nonce) ||
      typeof msg.account!=='string' || typeof msg.password!=='string' ||
      !msg.password || new TextEncoder().encode(msg.password).length>4096 ||
      new TextEncoder().encode(msg.account).length>512) return respond({ok:false});
  const url=new URL(sender.url);
  if (url.origin!==origin || url.username || url.password) return respond({ok:false});
  const port=chrome.runtime.connectNative('local.cove.fill');
  const item={port,origin,doc:sender.documentId,nonce:msg.nonce,ready:false,offer:true};
  pending.set(id,item);
  let answered=false;
  const answer=ok=>{
    if (!answered) {answered=true;respond({ok});}
  };
  item.cancel=()=>answer(false);
  const abort=text=>{
    answer(false);
    if(pending.get(id)===item) stop(id,text);
  };
  item.timer=setTimeout(()=>abort('保存请求已超时，未写入'),12000);
  port.onDisconnect.addListener(()=>{
    clearTimeout(item.timer);
    if (pending.get(id)===item) {
      pending.delete(id);
      answer(false);
      status(id,'!','请检查 Cove 是否已解锁并重试').catch(()=>{});
    }
  });
  async function validTab(){
    const current=await chrome.tabs.get(id);
    return pending.get(id)===item && current.active && !current.pendingUrl && current.url===sender.url;
  }
  port.onMessage.addListener(async reply=>{
    if(pending.get(id)!==item)return;
    if(reply.error)return abort(reply.error);
    if(!answered && reply.status==='ready' && reply.origin===origin) {
      try {
        if(!await validTab())return abort('页面已变化，未保存');
        item.ready=true;
        answer(true);
      } catch {abort('页面已关闭');}
    } else if(item.sent && reply.status) {
      stop(id,reply.status,true);
    } else abort('本机响应无效');
  });
  validTab().then(ok=>{
    if(!ok)return abort('页面已变化');
    port.postMessage({origin,action:'save',account:msg.account,password:msg.password});
    msg.account=msg.password='';
  }).catch(()=>abort('无法连接本机助手'));
  return true;
}

chrome.runtime.onMessage.addListener((msg,sender,respond)=>{
  if(sender.id!==chrome.runtime.id)return;
  if(sender.tab){
    const id=sender.tab.id,p=pending.get(id);
    if(msg.task==='beginSave')return beginSave(msg,sender,respond);
    if(msg.task==='inlineFill'){
      if(sender.frameId!==0 || !sender.documentId || !sender.origin?.startsWith('https://') ||
         !sender.tab.active || p || filling.has(id)){respond({ok:false});return}
      filling.add(id);
      (async()=>{
        const t=await chrome.tabs.get(id);
        if(!t.active || t.url!==sender.url || new URL(t.url).origin!==sender.origin || pending.has(id))return false;
        return await existing(t,sender.documentId)===true;
      })().then(ok=>respond({ok}),()=>respond({ok:false})).finally(()=>filling.delete(id));
      return true;
    }
    if(!p||sender.documentId!==p.doc||sender.frameId!==0||sender.origin!==p.origin||msg.nonce!==p.nonce)return;
    if(p.sent)return;
    if(msg.task==='dirty')stop(id,'表单内容已更改，请重新开启');
    if(msg.task==='submitted')finish(id);
    return;
  }
  if(sender.url!==chrome.runtime.getURL('panel.html'))return;
  (async()=>{
    const t=await chrome.tabs.get(msg.id);
    if(!t.active)return respond({error:'请先选中此页'});
    const p=pending.get(msg.id);
    if(msg.task==='state')return respond({waiting:!!p?.ready && !p.offer,busy:!!p?.offer});
    if(p?.offer)return respond({error:'请在 Cove 中完成保存'});
    if(msg.task==='cancel'){stop(msg.id,'已取消');return respond({})}
    if(!t.url?.startsWith('https://') || new URL(t.url).username || new URL(t.url).password || msg.origin!==new URL(t.url).origin)return respond({error:'请打开 HTTPS 登录页'});
    if(msg.task==='confirm'&&p?.origin===new URL(t.url).origin){finish(t.id);return respond({})}
    if(p)return respond({error:'请先完成或取消上次保存'});
    if(msg.task==='fill')existing(t);
    if(msg.task==='prepare')prepare(t).catch(()=>status(t.id,'!','此页面无法填充'));
    respond({});
  })().catch(()=>respond({error:'无法访问当前标签页'}));
  return true;
});
chrome.tabs.onRemoved.addListener(id=>{if(pending.has(id))stop(id,'页面已关闭')});
