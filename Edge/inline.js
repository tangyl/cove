// Isolated top frame only. No input values, account lookups or native calls during discovery.
(() => {
  if (self !== top || location.protocol !== 'https:' || location.username || location.password) return;
  let host,button,field,frame,dirty=true,busy=false,notice,feedback;
  const abort=new AbortController(),signal=abort.signal;
  const resize=new ResizeObserver(()=>schedule(true));
  const watch=new MutationObserver(records=>{
    if(!field && records.every(r=>r.type==='attributes' && r.attributeName!=='type') &&
       !document.querySelector('input[type="password" i]'))return;
    if(records.some(r=>r.target!==host))schedule(true);
  });
  const discover=()=>{
    if(!document.querySelector('input[type="password" i]'))return null;
    try{return fill(location.origin,null,'locate')}catch{return null}
  };
  function mount(){
    host=document.createElement('div');
    host.style.cssText='all:initial!important;position:fixed!important;z-index:2147483646!important;width:24px!important;height:24px!important;pointer-events:none!important;';
    const root=host.attachShadow({mode:'closed'});
    const style=document.createElement('style');
    style.textContent='button{display:grid;place-items:center;width:24px;height:24px;padding:0;border:none;border-radius:8px;background:#09645d;box-shadow:0 1px 4px #001e2933;cursor:pointer;pointer-events:auto}button:hover,button:focus-visible{outline:2px solid #26b8a3;outline-offset:2px}button:disabled{cursor:progress;opacity:.65}svg{pointer-events:none}span{position:absolute;top:29px;right:0;white-space:nowrap;background:#112b32;color:white;border-radius:6px;padding:6px 9px;font:12px system-ui}';
    button=document.createElement('button');
    button.type='button';button.title='用 Cove 填充登录信息';button.setAttribute('aria-label',button.title);
    const ns='http://www.w3.org/2000/svg',svg=document.createElementNS(ns,'svg');
    svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('width','24');svg.setAttribute('height','24');
    for(const [d,color,width] of [['M18 7A7.6 7.6 0 1 0 18 17','white','2.4'],['M12 10v5','#87f8d2','2'],['M12 10.5v.1','#87f8d2','4.6']]){
      const path=document.createElementNS(ns,'path');
      for(const [k,v] of Object.entries({d,fill:'none',stroke:color,'stroke-width':width,'stroke-linecap':'round'}))path.setAttribute(k,v);
      svg.append(path);
    }
    button.append(svg);
    notice=document.createElement('span');notice.hidden=true;notice.setAttribute('role','status');
    root.append(style,button,notice);
    button.addEventListener('click',async e=>{
      if(!e.isTrusted || busy || !document.hasFocus() || !navigator.userActivation.isActive)return;
      e.stopPropagation();e.preventDefault();
      const pair=discover();
      if(!pair || (pair.user||pair.pw)!==field)return schedule(true);
      globalThis.coveTarget={...pair,form:pair.pw.form};
      busy=true;button.disabled=true;notice.hidden=true;clearTimeout(feedback);
      try{
        const result=await chrome.runtime.sendMessage({task:'inlineFill'});
        if(!result?.ok){
          notice.textContent='未填充，请检查 Cove 或重试';notice.hidden=false;
          feedback=setTimeout(()=>notice.hidden=true,3200);
        }
      }catch{cleanup()}finally{delete globalThis.coveTarget;busy=false;button.disabled=false}
    });
    document.documentElement.append(host);
  }
  function schedule(rescan=false){
    dirty=dirty||rescan;
    if(!frame)frame=requestAnimationFrame(update);
  }
  function update(){
    frame=0;
    if(!chrome.runtime?.id)return cleanup();
    if(dirty){
      dirty=false;
      const pair=discover(),next=pair && (pair.user||pair.pw);
      if(next!==field){
        resize.disconnect();field=next;
        if(field)resize.observe(field);
        if(notice)notice.hidden=true;
      }
    }
    if(!field || !field.isConnected || document.visibilityState!=='visible')return host?.remove();
    const r=field.getBoundingClientRect();
    const y=Math.round(r.top+r.height/2);
    if(r.width<60 || r.height<20 || y<12 || y>innerHeight-12 || r.right<30 || r.left>innerWidth-30)return host?.remove();
    const visible=document.elementFromPoint(Math.max(1,Math.min(innerWidth-1,r.left+r.width/2)),y);
    if(visible!==field)return host?.remove();
    if(!host)mount();
    if(!host.isConnected)document.documentElement.append(host);
    let x=Math.round(r.right+6);
    const at=document.elementFromPoint(x+12,y);
    if(x+26>document.documentElement.clientWidth || (at && at!==host && !at.contains(field)))x=Math.round(r.right-30);
    host.style.setProperty('left',x+'px','important');
    host.style.setProperty('top',(y-12)+'px','important');
  }
  function cleanup(){
    abort.abort();watch.disconnect();resize.disconnect();cancelAnimationFrame(frame);host?.remove();
    clearTimeout(feedback);delete globalThis.coveTarget;
  }
  watch.observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['hidden','style','class','type','autocomplete','disabled','readonly','action','method','form','formaction','formmethod']});
  for(const event of ['resize','pageshow','focusin','transitionend','animationend','visibilitychange'])
    window.addEventListener(event,()=>schedule(true),{capture:true,passive:true,signal});
  window.addEventListener('scroll',()=>schedule(false),{capture:true,passive:true,signal});
  schedule(true);
})();
