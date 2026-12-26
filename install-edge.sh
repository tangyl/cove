#!/bin/bash
set -eu
cd "$(dirname "$0")"
umask 077
app="$(cd .. && pwd)/Cove.app"
codesign --verify --strict --deep "$app"
base="$HOME/Library/Application Support/CoveBridge"
hosts="$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts"
mkdir -p "$hosts" "$base/Edge"
python3 - "$base" "$hosts/local.cove.fill.json" "$app/Contents/MacOS/Cove" <<'PY'
from pathlib import Path
import sys,os,json,base64,hashlib,re,shutil,tempfile
base,manifest,binary=map(Path,sys.argv[1:])
config=json.loads(Path('Edge/manifest.json').read_text())
ident=''.join(chr(97+int(c,16)) for c in hashlib.sha256(base64.b64decode(config['key'])).hexdigest()[:32])
origin='chrome-extension://'+ident+'/'
assert origin in Path('Sources/Browser/Origin.swift').read_text() and binary.is_file()
if manifest.exists():
 old=json.loads(manifest.read_text())
 assert old['allowed_origins']==[origin] and old['name']=='local.cove.fill'
backup=Path(tempfile.mkdtemp(prefix='rollback-',dir=base))
if manifest.exists():shutil.copy2(manifest,backup/manifest.name)
shutil.copytree(base/'Edge',backup/'Edge')
def install(dst,raw):
 with tempfile.NamedTemporaryFile(dir=dst.parent,delete=False) as f:f.write(raw)
 os.replace(f.name,dst)
for name in ['icon.png','panel.html','panel.js','login.js','inline.js','forms.js','generator.js','save.js','worker.js','manifest.json']:
 install(base/'Edge'/name,(Path('Edge')/name).read_bytes())
install(manifest,json.dumps(dict(name='local.cove.fill',description='Cove KDBX for Microsoft Edge',path=str(binary),type='stdio',allowed_origins=[origin]),indent=2).encode())
print('Saved previous browser configuration:',backup.name)
PY
