// Isolated world. Discovery only inspects field types and form metadata.
const CoveForms = (() => {
  const hint = el => [el.autocomplete, el.name, el.id, el.placeholder, el.getAttribute('aria-label')]
    .join(' ').replace(/([a-z])([A-Z])/g, '$1 $2').replace(/[-_]/g, ' ').toLowerCase();
  const otp = el => /\b(?:otp|pin|totp|mfa|2fa|one time code|verification code|passcode|security code|cvc|cvv|cc csc)\b|验证码|动态码|支付密码/.test(hint(el));
  const previous = el => /\b(?:current|old|previous|existing)(?:\s*(?:pass(?:word)?|pwd))?\b|原密码|旧密码|当前密码/.test(hint(el));
  const next = el => /\bnew\s*(?:pass(?:word)?|pwd)\b|新密码|设置密码/.test(hint(el));
  const repeat = el => /confirm|repeat|retype|re enter|again|验证密码|确认密码|重复密码|再次输入/.test(hint(el));
  const visible = el => !el.disabled && !el.readOnly && el.isConnected && el.getClientRects().length &&
    el.checkVisibility({opacityProperty:true, visibilityProperty:true});
  function plan(form, submitter = null) {
    if (!(form instanceof HTMLFormElement) || !form.isConnected || self !== top || location.protocol !== 'https:' ||
        location.username || location.password || document.visibilityState !== 'visible') return null;
    try {
      // Controls named "action", "elements", etc. can mask the form's DOM properties.
      const property = key => Object.getOwnPropertyDescriptor(HTMLFormElement.prototype,key).get.call(form);
      const action = new URL(property('action'), location.href);
      const target = property('target');
      if (action.origin !== location.origin || action.protocol !== 'https:' || action.username || action.password ||
          property('method') !== 'post' || (target && target !== '_self') ||
          document.querySelector('base[target]') || form.querySelector('[formaction],[formmethod],[formtarget]')) return null;
      if (submitter && (!submitter.isConnected || submitter.form !== form || submitter.disabled ||
          submitter.type !== 'submit' || ['formaction','formmethod','formtarget'].some(a => submitter.hasAttribute(a)))) return null;
      const inputs = Array.from(property('elements')).filter(el => el instanceof HTMLInputElement && visible(el));
      const passwords = inputs.filter(el => el.type === 'password' && !otp(el));
      if (!passwords.length || passwords.length > 3) return null;
      const targets = passwords.filter(el => !previous(el));
      let fresh = targets.filter(next);
      if (fresh.length === 1 && targets.indexOf(fresh[0]) === targets.length-2 && repeat(targets.at(-1)))
        fresh = targets.slice(-2);
      if (!fresh.length && targets.length === 2 && repeat(targets[1])) fresh = targets;
      if (!fresh.length && passwords.length === 1 && /\b(signup|register|registration|sign.up)\b/i.test(
          [form.id,form.name,action.pathname,location.pathname].join(' '))) fresh = targets;
      const generating = fresh.length > 0;
      if (generating && (fresh.length > 2 || repeat(fresh[0]) ||
          fresh.at(-1) !== targets.at(-1) || targets.length - fresh.length > 1)) return null;
      if (!generating && (passwords.length !== 1 || repeat(passwords[0]) ||
          previous(passwords[0]) && !/current-password/i.test(passwords[0].autocomplete))) return null;
      const pw = generating ? fresh : passwords;
      const candidates = inputs.filter(el => ['email','text','tel'].includes(el.type) && !otp(el));
      const accounts = candidates.filter(el => /(^|\s)username(\s|$)/i.test(el.autocomplete));
      const likely = candidates.filter(el => el.type === 'email' ||
        /\b(user\s*name|email|login|account|user)\b|用户名|账号|邮箱/.test(hint(el)));
      const choose = accounts.length ? accounts : likely;
      const user = choose.length === 1 ? choose[0] : null;
      return {form, submitter, action:action.href, url:location.href, user, pw, generating};
    } catch { return null; }
  }
  function current(saved) {
    const now = saved && plan(saved.form, saved.submitter);
    return !!now && now.url === saved.url && now.action === saved.action && now.user === saved.user &&
      now.generating === saved.generating && now.pw.length === saved.pw.length &&
      now.pw.every((el,i) => el === saved.pw[i]);
  }
  function generate(targets) {
    const minimum = Math.max(12, ...targets.map(el => el.minLength));
    const maximum = Math.min(64, ...targets.map(el => el.maxLength < 0 ? 64 : el.maxLength));
    if (minimum > maximum) return null;
    const length = Math.min(maximum, Math.max(minimum, 24));
    const groups = ['abcdefghijkmnopqrstuvwxyz','ABCDEFGHJKLMNPQRSTUVWXYZ','23456789','!@#$%+-_'];
    const alphabet = groups.join('');
    function random(n) {
      const byte = new Uint8Array(1);
      do { crypto.getRandomValues(byte); } while (byte[0] >= 256 - (256 % n));
      return byte[0] % n;
    }
    const secret = groups.map(g => g[random(g.length)]);
    while (secret.length < length) secret.push(alphabet[random(alphabet.length)]);
    for (let i = length - 1; i > 0; i--) {
      const j = random(i + 1);
      [secret[i],secret[j]] = [secret[j],secret[i]];
    }
    return secret.join('');
  }
  function populate(saved) {
    if (!saved.generating || !current(saved)) return false;
    const secret = generate(saved.pw);
    if (!secret) return false;
    const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    for (const el of saved.pw) {
      if (!current(saved)) return false;
      set.call(el, secret);
      for (const type of ['input','change']) el.dispatchEvent(new Event(type,{bubbles:true}));
    }
    return current(saved);
  }
  return {plan, current, generate, populate};
})();
