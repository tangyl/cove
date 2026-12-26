// A generated password lives only in the intended form until the user elects to save it.
const CoveGenerated = new WeakSet();
(() => {
  if (self !== top || location.protocol !== 'https:' || location.username || location.password) return;
  let host, button, field, layout, timer;
  const resize = new ResizeObserver(schedule);
  function discover() {
    const forms = new Set();
    for (const input of document.querySelectorAll('input[type="password" i]')) {
      if (input.form) forms.add(input.form);
    }
    const plans = Array.from(forms, f => CoveForms.plan(f)).filter(p => p?.generating);
    const focused = document.activeElement === host ? field?.form : document.activeElement?.form;
    return plans.find(p => p.form === focused) || (plans.length === 1 ? plans[0] : null);
  }
  function mount() {
    host = document.createElement('div');
    host.style.cssText = 'all:initial!important;position:fixed!important;z-index:2147483646!important;pointer-events:none!important';
    const root = host.attachShadow({mode:'closed'});
    const style = document.createElement('style');
    style.textContent = [
      'button{display:flex;align-items:center;gap:5px;height:26px;padding:0 9px;border:1px solid #becff9;border-radius:9px;background:#eef3ff;color:#2347ac;font:600 12px system-ui;white-space:nowrap;cursor:pointer;pointer-events:auto;box-shadow:0 2px 5px #102b6b12}',
      'button:before{content:"✦";font-size:15px}button:hover,button:focus-visible{color:white;background:#345cdb;outline:2px solid #b7c9ff}',
      'button.mini{width:26px;padding:0;justify-content:center}.mini span{display:none}',
      'button.mini:is(:hover,:focus-visible) span{display:block;position:absolute;right:0;bottom:30px;background:#152342;color:white;border-radius:8px;padding:6px 10px}'
    ].join('');
    button = document.createElement('button');
    button.type = 'button';
    const label = document.createElement('span');
    label.textContent = '生成强密码';
    button.title = '使用 Cove 生成强密码';
    button.setAttribute('aria-label',button.title);
    button.append(label);
    root.append(style,button);
    button.addEventListener('click',e => {
      if (!e.isTrusted || !document.hasFocus() || !navigator.userActivation.isActive) return;
      e.preventDefault();
      e.stopPropagation();
      const plan = CoveForms.plan(field?.form);
      if (!plan?.generating || plan.pw[0] !== field) return schedule();
      const ok = CoveForms.populate(plan);
      if (ok) for (const el of plan.pw) CoveGenerated.add(el);
      label.textContent = ok ? '已生成 ✓' : '请手动设置';
      clearTimeout(timer);
      timer = setTimeout(() => { label.textContent = '生成强密码'; }, 1800);
    });
  }
  function schedule() {
    if (!layout) layout = requestAnimationFrame(update);
  }
  function update() {
    layout = 0;
    if (!chrome.runtime?.id) {watch.disconnect();resize.disconnect();host?.remove();return;}
    const next = discover()?.pw[0];
    if (next !== field) {
      resize.disconnect();
      field = next;
      if (field) resize.observe(field);
    }
    if (!field) return host?.remove();
    const r = field.getBoundingClientRect(), y = Math.round(r.top + r.height/2);
    if (r.width < 60 || r.height < 22 || y < 14 || y > innerHeight-14 ||
        document.elementFromPoint(r.left + r.width/2,y) !== field) return host?.remove();
    if (!host) mount();
    const beside = r.right + 112 < document.documentElement.clientWidth;
    const neighbor = beside && document.elementFromPoint(r.right+52,y);
    const mini = !beside || (!!neighbor && neighbor !== host && !neighbor.contains(field));
    button.classList.toggle('mini',mini);
    host.style.setProperty('top',(y-13)+'px','important');
    host.style.setProperty('left',Math.round(mini ? r.right-34 : r.right+6)+'px','important');
    if (!host.isConnected) document.documentElement.append(host);
  }
  const watch = new MutationObserver(records => {
    if (records.some(r => r.target !== host) && (field || document.querySelector('input[type="password" i]'))) schedule();
  });
  watch.observe(document.documentElement,{subtree:true,childList:true,attributes:true,
    attributeFilter:['action','method','target','type','form','disabled','hidden','readonly','autocomplete','name','style','class']});
  for (const type of ['scroll','resize','focusin','pageshow','visibilitychange','transitionend'])
    window.addEventListener(type,schedule,{capture:true,passive:true});
  schedule();
})();
