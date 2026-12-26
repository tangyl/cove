const get=id=>document.getElementById(id), info=get('info')
async function ping(){
  get('state').textContent='正在检查连接…'
  try{
    const r=await chrome.runtime.sendNativeMessage('local.cove.fill',{origin:'ping'})
    get('state').textContent=r?.backend==='KDBX'&&r.status==='ok' ?
      ({ready:'已连接 · 密码库已解锁',locked:'已连接 · 请先解锁 Cove',busy:'已连接 · 等待保存或刷新'}[r.state]||'已连接') :
      '请打开 Cove 并解锁'
  }catch{get('state').textContent='无法连接本机助手，请检查 Cove 安装位置并重新加载扩展'}
}
async function start(){
  get('ping').onclick=ping
  ping()
  const [tab]=await chrome.tabs.query({active:true,currentWindow:true})
  const url=new URL(tab.url||'about:blank')
  const ok=url.protocol==='https:'&&!url.username&&!url.password
  get('site').textContent=ok?url.origin:'请打开 HTTPS 登录页'
  const state=await chrome.runtime.sendMessage({task:'state',id:tab.id})
  const enabled=ok&&!state?.waiting&&!state?.busy
  if(state?.busy)info.textContent="请在 Cove 中完成保存。"
  for(const id of ['fill','prepare','matches'])get(id).hidden=!enabled
  const list=get('accounts'),origin=url.origin
  let revision=0,timer
  async function samePage(){
    const current=await chrome.tabs.get(tab.id)
    if(!enabled||!current.active||current.url!==tab.url||current.pendingUrl)throw Error()
  }
  async function openCove(choice){
    try{
      await samePage()
      const request=choice?{origin,action:'editAccount',choice}:{origin,action:'locate'}
      const reply=await chrome.runtime.sendNativeMessage('local.cove.fill',request)
      if(reply?.status==='located')window.close()
      else info.textContent=reply?.error||'请打开新版 Cove 并解锁。'
    }catch{info.textContent='页面或连接已变化，请重新打开扩展。'}
  }
  function clear(message){
    clearTimeout(timer)
    list.replaceChildren()
    get('count').textContent=message
    get('pages').hidden=true
  }
  async function load(offset=0){
    const id=++revision
    clear('正在查找账号…')
    try{
      await samePage()
      const r=await chrome.runtime.sendNativeMessage('local.cove.fill',{origin,action:'accounts',offset:String(offset)})
      await samePage()
      if(id!==revision)return
      if(r?.error){clear(r.error);return}
      const rows=JSON.parse(r.accounts),total=Number(r.total)
      get('count').textContent=total?'匹配账号 · '+total:'没有匹配账号'
      for(const row of rows){
        const button=document.createElement('button')
        button.className='entry'
        const text=document.createElement('span')
        const add=(parent,tag,value)=>{
          const el=document.createElement(tag)
          el.textContent=value
          parent.append(el)
        }
        add(text,'b',row.user||row.title)
        if(row.user&&row.user!==row.title)add(text,'em',row.title)
        button.append(text)
        add(button,'small',row.match)
        add(button,'strong','编辑 ↗')
        button.onclick=()=>openCove(row.choice)
        list.append(button)
      }
      list.scrollTop=0
      get('pages').hidden=total<=20
      get('prev').disabled=!offset
      get('next').disabled=offset+rows.length>=total
      get('prev').onclick=()=>load(offset-20)
      get('next').onclick=()=>load(offset+rows.length)
      if(rows.length)timer=setTimeout(()=>clear('列表已隐藏，点击刷新'),30000)
    }catch{if(id===revision)clear('请检查连接并重新打开扩展')}
  }
  get('locate').onclick=()=>openCove()
  get('ping').onclick=()=>{ping();if(enabled)return load()}
  if(enabled)await load()
  if(state?.waiting){
    get('confirm').hidden=!ok
    get('cancel').hidden=false
    info.textContent='请先确认网站已接受密码。若网页没有触发提交提示，可在 3 分钟内确认保存。'
  }
  for(const id of ['fill','prepare','confirm','cancel']){
    get(id).onclick=async()=>{
      try{
        const reply=await chrome.runtime.sendMessage({task:id,id:tab.id,origin:url.origin})
        if(reply?.error)info.textContent=reply.error
        else window.close()
      }catch{info.textContent='请重新打开扩展。'}
    }
  }
}
start().catch(()=>info.textContent='暂时不可用，请重新打开扩展。')
