'use strict';
const {DOMParser,XMLSerializer}=require('@xmldom/xmldom')
global.DOMParser=class extends DOMParser {
  constructor(){super({onError(){throw Error('xml')}})}
  parseFromString(s,t){if(/<!DOCTYPE/i.test(s))throw Error('xml');return super.parseFromString(s,t)}
}
global.XMLSerializer=XMLSerializer
const k=require('kdbxweb'), hash=require('hash-wasm')
k.CryptoEngine.setArgon2Impl(async(password,salt,memorySize,iterations,hashLength,parallelism,type,version)=>{
  if(version!==19 || ![0,2].includes(type)||memorySize>524288||parallelism>32||iterations>200)throw Error('unsupported')
  const f=type===2?hash.argon2id:hash.argon2d
  return (await f({password:new Uint8Array(password),salt:new Uint8Array(salt),memorySize,iterations,hashLength,parallelism,outputType:'binary'})).buffer
})

module.exports = k
