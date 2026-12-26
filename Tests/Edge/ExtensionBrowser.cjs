// Optional real MV3 smoke test in a disposable Edge profile. The page never
// leaves Playwright routing. Replace the native save transport before using it.
const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
const path=require('node:path');
const edge=path.resolve(__dirname,'../../Edge');
(async()=>{
  const context=await chromium.launchPersistentContext('',{
    executablePath:'/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
    headless:true,ignoreDefaultArgs:['--disable-extensions'],
    args:['--disable-extensions-except='+edge,'--load-extension='+edge]
  });
  try {
    const worker=context.serviceWorkers()[0]||await context.waitForEvent('serviceworker',{timeout:5000});
    assert.equal(worker.url(),'chrome-extension://ejfembelbfjifkeojgenljjlebmfemhh/worker.js');
    assert.equal(await worker.evaluate(()=>chrome.runtime.getManifest().version),require(path.join(edge,'manifest.json')).version);
    assert(await worker.evaluate(()=>{
      globalThis.calls=[];
      const mock=()=>{
        const onMessage={addListener(fn){this.send=fn}};
        return {onMessage,onDisconnect:{addListener(){}},disconnect(){},
          postMessage({action,origin,account,password}){
            calls.push({action,origin,valid:action==='save' ? account==='demo' && password?.length===24 : !password});
            onMessage.send({status:action==='save'?'ready':'saved',origin});
          }};
      };
      chrome.runtime.connectNative=mock;
      return chrome.runtime.connectNative===mock;
    }));
    const page=await context.newPage();
    const origin='https://example.test';
    let posts=0;
    await page.route('**/*',r=>{
      if(r.request().url()===origin+'/join' && r.request().method()==='POST'){
        posts++;
        return r.fulfill({contentType:'text/html',body:'<p>Done</p>'});
      }
      return r.fulfill({contentType:'text/html',body:
        '<form method=post action=/join><input name=user autocomplete=username><br>'+
        '<input name=p type=password autocomplete=new-password style="width:280px;height:38px"><br>'+
        '<input name=q type=password autocomplete=new-password><br><button>Submit</button></form>'});
    });
    await page.goto(origin+'/register');
    page.setDefaultTimeout(5000);
    await page.bringToFront();
    await page.locator('[name=user]').fill('demo');
    await page.waitForFunction(()=>document.querySelector('html > div[style*="2147483646"]'));
    const field=await page.locator('[name=p]').boundingBox();
    await page.mouse.click(field.x+field.width+30,field.y+field.height/2);
    assert(await page.evaluate(()=>{
      const form=document.forms[0];
      return form.p.value.length===24 && form.p.value===form.q.value;
    }));
    await page.getByRole('button',{name:'Submit'}).click();
    assert.equal(posts,0);
    assert.deepEqual(await worker.evaluate(()=>calls),[]);
    // "仅提交" receives focus first. Tab explicitly selects "保存到 Cove".
    await page.keyboard.press('Tab');
    await page.keyboard.press('Enter');
    await page.waitForURL(origin+'/join',{timeout:5000});
    assert.equal(posts,1);
    assert.deepEqual(await worker.evaluate(()=>calls),[
      {action:'save',origin,valid:true},{action:'confirm',origin,valid:true}
    ]);
    console.log('PASS isolated Edge MV3 extension, generated pair, explicit save and one same-origin POST navigation');
  }finally{await context.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
