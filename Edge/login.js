// This function runs in the isolated world of the active top-level document.
function fill(origin, credential, mode) {
  if (location.origin !== origin || location.protocol !== "https:" || self !== top ||
      document.visibilityState !== "visible") return false;
  const available = el => !el.readOnly && !el.disabled && el.getClientRects().length &&
      el.checkVisibility({opacityProperty:true,visibilityProperty:true});
  const fields = [...document.querySelectorAll('input')].filter(available);
  const passwords = fields.filter(el => el.type === 'password');
  if (passwords.length !== 1) return false;
  const pw = passwords[0];
  if (/new-password|one-time-code/i.test(pw.autocomplete)) return false;
  const safe = () => location.origin === origin && pw.isConnected && available(pw) &&
    pw.type === "password" && (!pw.form || (new URL(pw.form.action, location.href).origin === origin &&
    pw.form.method === "post" && !pw.form.querySelector('[formaction],[formmethod]')));
  if (!safe()) return false;
  const users = fields.filter(el => el.form === pw.form && ['email','text','tel'].includes(el.type) &&
    (el.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING));
  const user = users.find(el => el.autocomplete === 'username' || el.type === 'email') ??
      (users.length === 1 ? users[0] : null);
  if (typeof CoveForms !== 'undefined' && pw.form && CoveForms.plan(pw.form)?.generating) return false;
  if (mode === 'locate') return {user,pw};
  if (mode === 'inline') {
    const clicked=globalThis.coveTarget;
    if(!clicked || clicked.pw!==pw || clicked.user!==user || clicked.form!==pw.form) return false;
  }
  if (!credential) return true;
  const set = (el,value) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(el,value);
    el.dispatchEvent(new Event('input',{bubbles:true}));
    el.dispatchEvent(new Event('change',{bubbles:true}));
  };
  if (user && credential.account) set(user,credential.account);
  if (!safe() || (mode==='inline' && (globalThis.coveTarget?.pw!==pw || globalThis.coveTarget.form!==pw.form))) return false;
  set(pw,credential.password);
  return true;
}
