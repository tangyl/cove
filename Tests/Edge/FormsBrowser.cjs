// Optional integration test. Use an isolated Edge instance, fake HTTPS pages
// and an in-memory native messaging stub. No real website or vault is opened.
const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
const fs=require('node:fs'), path=require('node:path');
const edge=path.resolve(__dirname,'../../Edge');
const scripts=require(path.join(edge,'manifest.json')).content_scripts[0].js;
const current='<input type=password autocomplete=current-password id=old placeholder="当前密码">';
const pair='<input type=password autocomplete=new-password id=fresh placeholder="新密码"><input type=password autocomplete=new-password id=again placeholder="确认密码">';
(async()=>{
  const browser=await chromium.launch({executablePath:'/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',headless:true});
  try{
    const page=await browser.newPage({viewport:{width:860,height:560}});
    page.setDefaultTimeout(3500);
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    let markup;
    await page.route('**/*',r=>r.fulfill({contentType:'text/html; charset=utf-8',body:markup}));
    async function fixture(inputs,opts={}){
      markup='<!doctype html><meta charset=utf-8><style>body{background:#f4f6fc;color:#233759;font:15px system-ui}form{margin:60px auto;padding:28px;background:white;border-radius:20px;width:320px}input,button{display:block;width:100%;padding:12px;margin:15px 0;border:1px solid #d4daea;border-radius:9px;box-sizing:border-box}button{background:#385ada;color:white;font:15px system-ui}</style>'+
        '<form method="'+(opts.method||'post')+'" action="'+(opts.action||'/session')+'"><h2>示例网站</h2>'+
        '<input type=email autocomplete=username id=account placeholder="邮箱">'+inputs+'<button id=send type=submit>继续</button></form>';
      await page.goto('https://example.test/account');
      await page.evaluate(()=>{
        window.stats={reads:0,tasks:[],submitted:0,submitter:null};
        window.rejectSave=false;
        document.querySelector('form').addEventListener('submit',e=>{
          e.preventDefault(); stats.submitted++;stats.submitter=e.submitter?.id;
        });
        window.chrome.runtime={id:'test',sendMessage:async m=>{
          stats.tasks.push(m.task);
          if(m.task==='beginSave'){
            stats.correct=m.account==='test@example.test' && !!m.password;
            if(window.changeForm)document.querySelector('form').action='/changed';
          }
          return {ok:!window.rejectSave};
        }};
        const desc=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');
        for(const el of document.querySelectorAll('input')){
          Object.defineProperty(el,'value',{get(){stats.reads++;return desc.get.call(el)},set:desc.set});
        }
        window.nativeValue=id=>desc.get.call(document.getElementById(id));
      });
      // Open the test-only shadow roots so Playwright can address controls by label.
      for(const file of scripts){
        const source=fs.readFileSync(path.join(edge,file),'utf8').replaceAll("mode:'closed'","mode:'open'");
        await page.addScriptTag({content:source});
      }
      await page.locator('#account').fill('test@example.test');
      await page.evaluate(()=>{stats.reads=0});
    }
    const click=name=>page.getByRole('button',{name,exact:true}).click();
    const stats=()=>page.evaluate(()=>window.stats);
    const generate=()=>click('使用 Cove 生成强密码');
    await fixture(current+pair);
    await page.locator('#old').fill('test-old');
    await page.evaluate(()=>{stats.reads=0});
    await generate();
    assert(await page.evaluate(()=>nativeValue('old')==='test-old' && nativeValue('fresh')===nativeValue('again') && nativeValue('fresh').length===24));
    assert.equal((await stats()).reads,0);
    if(process.env.COVE_TEST_SHOTS){
      await page.waitForTimeout(1900);
      await page.screenshot({path:path.join(process.env.COVE_TEST_SHOTS,'generated.png')});
    }
    await click('继续');
    await page.getByRole('dialog').waitFor();
    assert.deepEqual(await stats(),{reads:0,tasks:[],submitted:0,submitter:null});
    if(process.env.COVE_TEST_SHOTS)await page.screenshot({path:path.join(process.env.COVE_TEST_SHOTS,'save.png')});
    await click('保存到 Cove');
    const saved=await stats();
    assert.equal(saved.submitted,1);
    assert.equal(saved.submitter,'send');
    assert(saved.correct && saved.reads>0);
    assert.deepEqual(saved.tasks,['beginSave','submitted']);
    console.log('PASS generate in new fields only, submit preview without reads, explicit save resumes once');
    await fixture(current);
    await page.locator('#old').fill('test-pass');
    await page.evaluate(()=>{stats.reads=0});
    await page.locator('#old').press('Enter');
    await click('仅提交');
    assert.deepEqual(await stats(),{reads:0,tasks:[],submitted:1,submitter:'send'});
    await click('继续');
    await page.keyboard.press('Escape');
    assert.equal((await stats()).reads,0);
    assert.equal((await stats()).submitted,1);
    console.log('PASS Enter, skip and Escape never read values');
    await fixture(pair);
    await generate();
    await page.locator('#again').fill('different');
    await click('继续');await click('保存到 Cove');
    assert.deepEqual((await stats()).tasks,[]);
    await click('返回编辑');
    await generate();
    await page.evaluate(()=>{window.changeForm=true});
    await click('继续');await click('保存到 Cove');
    assert.deepEqual((await stats()).tasks,['beginSave','dirty']);
    assert.equal((await stats()).submitted,0);
    console.log('PASS confirmation mismatch and form changes cancel saving');
    await fixture(current);
    await page.locator('#old').fill('test-pass');
    await page.evaluate(()=>{window.rejectSave=true});
    await click('继续');await click('保存到 Cove');
    assert.equal((await stats()).submitted,0);
    await click('仅提交');
    assert.equal((await stats()).submitted,1);
    for(const [fields,opts] of [[current,{method:'get'}],[current,{action:'https://other.test/'}],
        [current+'<input name=action>',{action:'https://other.test/'}],
        ['<input type=password id=old autocomplete=one-time-code>',{}]]){
      await fixture(fields,opts);
      await page.locator('#old').fill('test-only');
      await click('继续');
      assert.equal((await stats()).submitted,1);
      assert.deepEqual((await stats()).tasks,[]);
    }
    await fixture(current);
    await page.locator('#old').fill('test-only');
    await page.evaluate(()=>document.querySelector('form').requestSubmit());
    assert.deepEqual((await stats()).tasks,[]);
    assert.equal((await stats()).submitted,1);
    console.log('PASS locked host fallback, GET, cross-origin, OTP and scripted submits');
    await fixture('<input type=password name=old id=old><input type=password name=newPassword id=fresh><input type=password name=confirm id=again>');
    await page.locator('#old').fill('existing');
    await page.evaluate(()=>{
      const copy=document.forms[0].cloneNode(true);
      copy.id='other';
      for (const node of copy.querySelectorAll('[id]'))node.removeAttribute('id');
      document.body.append(copy);
    });
    await page.locator('#fresh').focus();
    await generate();
    assert(await page.evaluate(()=>nativeValue('old')==='existing' && nativeValue('fresh').length===24 &&
      nativeValue('again')===nativeValue('fresh') && !document.forms[1].elements.newPassword.value));
    await fixture(current);
    await page.evaluate(()=>{
      const field=document.querySelector('#old');
      field.value='synthetic';
      field.dispatchEvent(new Event('input',{bubbles:true}));
    });
    await click('继续');
    assert.equal((await stats()).submitted,1);
    assert.deepEqual((await stats()).tasks,[]);
    assert.deepEqual(errors,[]);
    console.log('PASS focused form only, unmarked old password preserved, no duplicate prompt after synthetic fill');
  }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
