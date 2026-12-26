// Ensure that the standard kdbxweb verification routine covers the terminal
// record too. Applied to our vendored Node build only. Fail closed on updates.
const fs=require('node:fs')
const path=require.resolve('kdbxweb')
const source=fs.readFileSync(path,'utf8')
const mark='// Cove: require a verified end record'
if(source.includes(mark))process.exit(0)
const start=source.indexOf('function getBlockHmac(')
const block=source.indexOf('const ret = new Uint8Array(totalLength);',start)
const end=source.indexOf('return Promise.resolve(ret.buffer);',block)
if(start<0||block<0||end<0||end-block>600||!source.slice(start,block).includes('invalid hash block'))throw Error('Review kdbxweb build before continuing')
const patch=`${mark}
                return getBlockHmac(key, blockIndex, 0, new ArrayBuffer(0)).then((digest) => {
                    if (stm.pos !== data.byteLength || !(0, byte_utils_1.arrayBufferEquals)(digest, blockHash)) {
                        throw new kdbx_error_1.KdbxError(consts_1.ErrorCodes.FileCorrupt, 'invalid final record');
                    }
                    ${source.slice(block,end)}
                    return ret.buffer;
                });`
fs.writeFileSync(path,source.slice(0,block)+patch+source.slice(end+'return Promise.resolve(ret.buffer);'.length))
