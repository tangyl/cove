// Never inspect field contents on load, input or submission. A trusted click on
// the isolated save control is the only path that may read this form's values.
(() => {
  if (self !== top || location.protocol !== 'https:' || location.username || location.password) return;
  const edited = new WeakSet();
  let intent, active, resuming;
  window.addEventListener('input', event => {
    const el = event.target;
    if (!(el instanceof HTMLInputElement) || el.type !== 'password') return;
    CoveGenerated.delete(el);
    if (event.isTrusted) edited.add(el);
    else edited.delete(el);
  },true);
  function remember(form) {
    const token = intent = {form};
    setTimeout(() => { if (intent === token) intent = null; }, 0);
  }
  window.addEventListener('click',event => {
    if (!event.isTrusted) return;
    const el = event.target.closest?.('button,input');
    if (el?.type === 'submit' && el.form) remember(el.form);
  },true);
  window.addEventListener('keydown',event => {
    if (event.isTrusted && !event.isComposing && event.key === 'Enter' && event.target.form)
      remember(event.target.form);
  },true);

  function prompt(saved) {
    const host = document.createElement('div');
    host.style.cssText = 'all:initial!important';
    const root = host.attachShadow({mode:'closed'});
    const dialog = document.createElement('dialog');
    const style = document.createElement('style');
    style.textContent = [
      'dialog{box-sizing:border-box;width:min(390px,92vw);padding:22px;border:1px solid #8190aa38;border-radius:18px;background:#fff;color:#18223b;box-shadow:0 20px 80px #09102640;font:14px/1.6 system-ui}',
      'dialog::backdrop{background:#0d193849}header{display:flex;align-items:center;gap:9px;font-weight:650;color:#3758c0}',
      'i{display:grid;place-items:center;width:26px;height:26px;background:#375ed3;color:white;border-radius:8px;font:700 17px system-ui}',
      'strong{display:block;font-size:19px;margin:14px 0 3px}b{display:block;overflow-wrap:anywhere;unicode-bidi:isolate;font-weight:550}',
      'p{font-size:13px;color:#58647b;margin:10px 0 18px}footer{display:flex;gap:7px;align-items:center}',
      'button{border:none;color:#243453;background:#eef1f6;padding:9px 12px;border-radius:9px;font:550 13px system-ui;cursor:pointer}',
      'button:first-child{background:transparent;color:#60708b;margin-right:auto;padding-left:0}button:last-child{background:#345bdb;color:white}',
      'button:focus-visible{outline:2px solid #85a1ff;outline-offset:2px}button:disabled{opacity:.5;cursor:wait}',
      '@media(prefers-color-scheme:dark){dialog{background:#20232e;color:white}header{color:#97b2ff}p,button:first-child{color:#bfc9de}button{background:#383e50;color:white}}'
    ].join('');
    function node(parent,tag,text) {
      const el = document.createElement(tag);
      el.textContent = text;
      parent.append(el);
      return el;
    }
    const header = node(dialog,'header','');
    node(header,'i','C');node(header,'span','Cove');
    node(dialog,'strong',saved.generating ? '保存这次的新密码？' : '保存这次登录？').id = 'title';
    dialog.setAttribute('aria-labelledby','title');
    node(dialog,'b',location.origin);
    const note = node(dialog,'p','点「保存到 Cove」才会读取本次账号和密码并继续提交。网站接受后，请在 Mac 上确认保存。');
    note.setAttribute('role','status');
    const footer = node(dialog,'footer','');
    const back = node(footer,'button','返回编辑');
    const skip = node(footer,'button','仅提交');
    const save = node(footer,'button','保存到 Cove');
    for (const b of [back,skip,save]) b.type = 'button';
    skip.autofocus = true;
    root.append(style,dialog);
    document.documentElement.append(host);
    let waiting = false, closed = false, nonce;
    function cancelPending() {
      if (nonce) chrome.runtime.sendMessage({task:'dirty',nonce}).catch(()=>{});
      nonce = null;
    }
    function close() {
      if (closed) return;
      closed = true;
      active = null;
      clearTimeout(timeout);
      window.removeEventListener('pagehide',close);
      cancelPending();
      dialog.close();host.remove();
    }
    const timeout = setTimeout(close,60000);
    window.addEventListener('pagehide',close);
    active = close;
    dialog.addEventListener('cancel',close);
    const trusted = e => e.isTrusted && !closed && dialog.open &&
      document.hasFocus() && navigator.userActivation.isActive;
    function resume() {
      if (!CoveForms.current(saved)) return close();
      const ticket = {saved,nonce};
      nonce = null;
      close();
      resuming = ticket;
      try {
        if (CoveForms.current(saved))
          HTMLFormElement.prototype.requestSubmit.call(saved.form,saved.submitter || undefined);
      } finally {
        resuming = null;
        if (ticket.nonce) chrome.runtime.sendMessage({task:'dirty',nonce:ticket.nonce}).catch(()=>{});
      }
    }
    back.onclick = e => { if (trusted(e)) close(); };
    skip.onclick = e => { if (trusted(e) && !waiting) resume(); };
    save.onclick = async e => {
      if (!trusted(e) || waiting || !CoveForms.current(saved)) return close();
      const [first,second] = saved.pw;
      const account = saved.user?.value || '';
      const password = first.value;
      if (!password || (second && second.value !== password)) {
        note.textContent = '密码为空或两次输入不一致，请返回编辑。';
        return;
      }
      waiting = save.disabled = skip.disabled = true;
      note.textContent = '正在连接本机 Cove…';
      nonce = crypto.randomUUID();
      try {
        const result = await chrome.runtime.sendMessage({task:'beginSave',nonce,account,password});
        if (closed) return;
        if (!result?.ok) throw Error();
        if (!document.hasFocus() || !CoveForms.current(saved) ||
            (saved.user?.value || '') !== account || saved.pw.some(el => el.value !== password)) return close();
        resume();
      } catch {
        cancelPending();
        note.textContent = '未提交。请先解锁或检查 Cove，重试或选择「仅提交」。';
      } finally {
        waiting = save.disabled = skip.disabled = false;
      }
    };
    try {dialog.showModal();skip.focus();} catch {close();return false;}
    return true;
  }
  window.addEventListener('submit',event => {
    if (!event.isTrusted || !event.cancelable || event.defaultPrevented) return;
    const form = event.target;
    if (resuming?.saved.form === form) {
      const ticket = resuming;
      resuming = null;
      if (ticket.nonce && ticket.saved.submitter === event.submitter && CoveForms.current(ticket.saved)) {
        chrome.runtime.sendMessage({task:'submitted',nonce:ticket.nonce}).catch(()=>{});
        ticket.nonce = null;
      }
      return;
    }
    if (!chrome.runtime?.id || active || intent?.form !== form || !document.hasFocus() ||
        !navigator.userActivation.isActive) return;
    intent = null;
    const saved = CoveForms.plan(form,event.submitter);
    if (!saved || !saved.pw.some(el => edited.has(el) || CoveGenerated.has(el))) return;
    if (prompt(saved)) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  },true);
})();
