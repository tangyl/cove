'use strict'
// Data only. The worker has no path to the selected file, no vault password
// and no ability to spawn plugins. The caller supplies approved file bytes.
const {parseDocument}=require('yaml')
const {X509Certificate,createPrivateKey}=require('node:crypto')
function requireValid(ok,why='格式或认证方式不支持'){
  if(!ok)throw Error(why)
}
const label=s=>typeof s==='string' && /^[A-Za-z0-9_@][A-Za-z0-9_.:@/+~-]{0,511}$/.test(s)
const namespace=s=>typeof s==='string' && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(s)
function decoded(value){
  requireValid(typeof value==='string'&&value.length<=65536)
  const b=Buffer.from(value,'base64')
  requireValid(b.length && b.toString('base64')===value.replace(/[\r\n]/g,''))
  return b
}
function pem(b){
  const text=b.toString('utf8').trim()
  requireValid(text.startsWith('-----BEGIN CERTIFICATE-----') && text.endsWith('-----END CERTIFICATE-----'),'无效的 PEM 证书')
  const blocks=text.split(/(?=-----BEGIN CERTIFICATE-----)/g)
  requireValid(blocks.every(x=>/^-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\s]+-----END CERTIFICATE-----\s*$/.test(x)))
  return blocks.map(x=>new X509Certificate(x))
}
function index(items,kind){
  requireValid(Array.isArray(items)&&items.length<=256)
  const result=new Map()
  for(const item of items){
    requireValid(label(item.name)&&!result.has(item.name)&&item[kind]&&typeof item[kind]==='object')
    result.set(item.name,item[kind])
  }
  return result
}
// Recognize only the fixed AWS EKS token flow. Never preserve a plugin path,
// arbitrary arguments, environment, profiles or commands from the file.
function eks(e){
  const unsupported='外部认证插件未获支持'
  requireValid(e && e.command==='aws' && Array.isArray(e.args) && !e.env?.length,unsupported)
  const flags=new Map(),words=[]
  for(let i=0;i<e.args.length;i++){
    const a=e.args[i]
    if(['--region','--cluster-name','--output'].includes(a)){
      requireValid(!flags.has(a),unsupported)
      flags.set(a,e.args[++i])
    }else words.push(a)
  }
  const region=flags.get('--region'),name=flags.get('--cluster-name')
  requireValid(words.length===2 && words[0]==='eks' && words[1]==='get-token' &&
    (!flags.has('--output')||flags.get('--output')==='json') &&
    typeof name==='string'&&/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$/.test(name) &&
    typeof region==='string'&&/^[a-z]{2}(-[a-z]+){1,3}-[0-9]+$/.test(region),unsupported)
  return {name,region}
}
function parseKube(r){
  const raw=Buffer.from(r.blob,'base64')
  requireValid(raw.length>0&&raw.length<=2*1024*1024)
  const doc=parseDocument(raw.toString('utf8'),{strict:true,uniqueKeys:true,merge:false,resolveKnownTags:false,logLevel:'error'})
  requireValid(!doc.errors.length&&!doc.warnings.length)
  const src=doc.toJS({maxAliasCount:0})
  requireValid(src?.apiVersion==='v1'&&src.kind==='Config')
  const clusters=index(src.clusters,'cluster'),users=index(src.users,'user'),contexts=index(src.contexts,'context')
  const profiles=[],issues=[],files=new Set()
  for(const [name,ctx] of contexts){
    try{
      const c=clusters.get(ctx.cluster),u=users.get(ctx.user)
      requireValid(c && u && namespace(ctx.namespace||'default'),'找不到集群、账号或有效命名空间')
      requireValid(!c['insecure-skip-tls-verify']&&!c['proxy-url']&&!c['tls-server-name'],'不允许关闭 TLS、代理或覆盖主机')
      const uri=new URL(c.server)
      requireValid(uri.protocol==='https:' && !uri.username && !uri.password && !uri.search && !uri.hash &&
        typeof c.server==='string' && /^https:\/\/[a-zA-Z0-9.:[\]-]+(?:\/[a-zA-Z0-9_./~-]*)?$/.test(c.server) &&
        uri.pathname.split('/').every(s=>s!=='.'&&s!=='..'),'需使用有效的 HTTPS 地址')
      requireValid(!['username','password','auth-provider','as','as-uid','as-groups','as-user-extra'].some(x=>x in u),'不支持基础认证、身份模拟或旧插件')
      function read(obj,data,path){
        if(path in obj){
          const p=obj[path]
          requireValid(!(data in obj)&&typeof p==='string'&&p.length<512&&/^[a-zA-Z0-9._/+ -]+$/.test(p)&&!p.split('/').includes('..'),'引用文件路径无效')
          if(!Object.hasOwn(r.contents||{},p)){files.add(p);return null}
          return decoded(r.contents[p])
        }
        return data in obj?decoded(obj[data]):undefined
      }
      const ca=read(c,'certificate-authority-data','certificate-authority')
      const cert=read(u,'client-certificate-data','client-certificate'),key=read(u,'client-key-data','client-key')
      requireValid(!('__unsupported_token_data' in u))
      const tokenFile=read(u,'__unsupported_token_data','tokenFile')
      requireValid(!('token' in u && tokenFile!==undefined))
      requireValid(![ca,cert,key,tokenFile].includes(null),'需手动选择引用的文件')
      const token=tokenFile?tokenFile.toString('utf8').trim():u.token
      requireValid(Number(token!==undefined)+Number(!!(cert||key))+Number(!!u.exec)===1,'凭据缺失或混用多种身份')
      const k={context:name,cluster:ctx.cluster,identity:ctx.user,namespace:ctx.namespace||'default',
        server:c.server,ca:ca?.toString('base64')||'',preferred:src['current-context']===name}
      if(ca)pem(ca)
      if(u.exec){
        k.eks=eks(u.exec)
        requireValid(ca&&/\.eks\.(amazonaws\.com(\.cn)?|api\.aws)$/.test(uri.hostname),'请核对 EKS 端点和 CA')
      }else if(token!==undefined){
        requireValid(typeof token==='string'&&/^[a-zA-Z0-9._~+/=-]{1,16384}$/.test(token),'Token 格式无效')
        k.token=token
        if(token.split('.').length===3){
          try{
            const exp=JSON.parse(Buffer.from(token.split('.')[1],'base64url')).exp
            if(Number.isSafeInteger(exp)&&exp>0&&exp<253402300800)k.expires=exp
          }catch{}
        }
      }else{
        requireValid(cert&&key,'缺少客户端证书或私钥')
        const chain=pem(cert),privateKey=createPrivateKey({key,format:'pem'})
        requireValid(chain[0].checkPrivateKey(privateKey),'客户端证书与私钥不匹配')
        k.expires=Math.floor(Math.min(...chain.map(x=>Date.parse(x.validTo)))/1000)
        k.starts=Math.floor(Math.max(...chain.map(x=>Date.parse(x.validFrom)))/1000)
        k.certificate=cert.toString('utf8')
        k.privateKey=privateKey.export({type:'pkcs8',format:'pem'}).toString()
      }
      requireValid(Buffer.byteLength(JSON.stringify(k))<28000 && k.ca.length<12000,'单个配置过大')
      profiles.push(k)
    }catch(e){
      // Do not forward YAML or crypto diagnostics. They may contain input.
      issues.push(name+' · '+(/^[\u4e00-\u9fff]/.test(e.message)?e.message:'配置、证书或私钥无效'))
    }
  }
  return {rows:[],groups:[],version:'',kubeImport:{profiles,issues,files:[...files]}}
}
module.exports={parseKube}
