'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const { randomUUID } = require('node:crypto')
const { spawnSync } = require('node:child_process')
const request = require('../../Worker/vault.cjs')
const k = require('../../Worker/lib/runtime.cjs')
const { index } = require('../../Worker/lib/entries.cjs')

async function main(folder) {
  const password = randomUUID(), key = folder + '/test', file = folder + '/pair.kdbx'
  const gen = spawnSync('/usr/bin/ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'unit-test', '-f', key])
  assert.equal(gen.status, 0)
  const secret = fs.readFileSync(key, 'utf8'), sshPublicKey = fs.readFileSync(key + '.pub', 'utf8').trim()
  const initial = await request({op:'create', password})
  const row = {id:'', group:initial.groups[0].id, title:'test', kind:'SSH 密钥', secret, sshPublicKey,
    user:'', url:'', notes:'', tags:[], links:[], otp:''}
  const saved = await request({op:'edit', password, blob:initial.blob, row})
  const bytes = Buffer.from(saved.blob, 'base64')
  const db = await k.Kdbx.load(Uint8Array.from(bytes).buffer, new k.Credentials(k.ProtectedValue.fromString(password)))
  const entry = index(db).entries.get(saved.selected)
  for (const [name, value] of [['Password', secret], ['Cove SSH Public Key', sshPublicKey]]) {
    assert(entry.fields.get(name) instanceof k.ProtectedValue)
    assert(entry.fields.get(name).getText() === value)
    assert(!bytes.includes(value))
  }
  fs.writeFileSync(file, bytes, {mode:0o600})
  const cli = '/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli'
  const output = spawnSync(cli, ['export',file], {input:password+'\n'})
  assert.equal(output.status, 0)
  assert(output.stdout.includes(sshPublicKey) && output.stdout.includes(secret.trim()))
  console.log('PASS KDBX protected public and private key fields, KeePassXC independent pair readback')
}
const folder = fs.mkdtempSync(os.tmpdir()+'/cove-pair-')
main(folder).finally(()=>fs.rmSync(folder, {recursive:true,force:true})).catch(()=>{console.error('FAIL SSH pair readback');process.exitCode=1})
