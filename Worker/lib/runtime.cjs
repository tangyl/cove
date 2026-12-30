'use strict';
const {DOMParser,XMLSerializer}=require('@xmldom/xmldom')
global.DOMParser=class extends DOMParser {
  constructor(){super({onError(){throw Error('xml')}})}
  parseFromString(s,t){if(/<!DOCTYPE/i.test(s))throw Error('xml');return super.parseFromString(s,t)}
}
global.XMLSerializer=XMLSerializer
const k=require('kdbxweb'), hash=require('hash-wasm')
// In KDBX 3.1 a zero-length attachment in Meta/Binaries has an ID but
// no base64 text. kdbxweb 2.1.1 otherwise drops it and all references to it.
// Do not synthesize missing references or accept empty compressed data.
const readBinary=k.XmlUtils.getProtectedBinary
k.XmlUtils.getProtectedBinary=function(node){
  const result=readBinary(node)
  if(result!==undefined || node.tagName!=='Binary' || node.parentNode?.tagName!=='Binaries' ||
     node.parentNode.parentNode?.tagName!=='Meta' || !/^\d+$/.test(node.getAttribute('ID')) ||
     node.hasAttribute('Ref') || node.hasChildNodes() || !/^(false)?$/i.test(node.getAttribute('Compressed')||'') ||
     !/^(true|false)?$/i.test(node.getAttribute('Protected')||''))return result
  const empty=new ArrayBuffer(0)
  return /^true$/i.test(node.getAttribute('Protected')||'') ? k.ProtectedValue.fromBinary(empty):empty
}
k.CryptoEngine.setArgon2Impl(async(password,salt,memorySize,iterations,hashLength,parallelism,type,version)=>{
  if(version!==19 || ![0,2].includes(type)||memorySize>524288||parallelism>32||iterations>200)throw Error('unsupported')
  const f=type===2?hash.argon2id:hash.argon2d
  return (await f({password:new Uint8Array(password),salt:new Uint8Array(salt),memorySize,iterations,hashLength,parallelism,outputType:'binary'})).buffer
})

module.exports = k
