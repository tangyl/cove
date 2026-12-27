#!/bin/bash
# Cove 4.8 Edge registration for the current macOS user.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
cd "$(dirname "$0")"
die(){ echo "安装已停止。$*" >&2; exit 1; }
app=/Applications/Cove.app
if [[ $# -eq 2 && $1 == --app ]]; then app=$2; elif [[ $# != 0 ]]; then die '可用参数为 --app /path/to/Cove.app'; fi
[[ "$app" == /* && -d "$app" && ! -L "$app" ]] || die '请先将 Cove.app 安装到「应用程序」。'
bin="$app/Contents/MacOS/Cove"
info="$app/Contents/Info.plist"
[[ -x "$bin" && -f "$info" ]] || die '找不到 Cove。'
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == local.tangyl.CoveTwo && "$(plutil -extract CFBundleShortVersionString raw "$info")" == 4.10.1 ]] || die '请安装配套的 Cove 4.10.1。'
codesign --verify --strict --deep "$app" || die '应用签名校验失败。'
support="$HOME/Library/Application Support"
base="$support/CoveBridge"
target="$base/Edge"
hosts="$support/Microsoft Edge/NativeMessagingHosts"
manifest="$hosts/local.cove.fill.json"
origin='chrome-extension://ejfembelbfjifkeojgenljjlebmfemhh/'
for path in "$base" "$target" "$hosts" "$manifest"; do
    [[ ! -L "$path" ]] || die "请检查符号链接 $path"
done
if [[ -e "$manifest" ]]; then
    [[ -f "$manifest" && "$(plutil -extract name raw "$manifest")" == local.cove.fill && "$(plutil -extract allowed_origins.0 raw "$manifest")" == "$origin" ]] || die '本机助手配置与 Cove 不符，已保留原文件。'
fi
if [[ -e "$target" ]]; then
    [[ -d "$target" && -f "$target/manifest.json" && "$(plutil -extract key raw "$target/manifest.json")" == "$(plutil -extract key raw Edge/manifest.json)" ]] || die '扩展目录已有其他内容，已保留原目录。'
fi
mkdir -p "$base" "$hosts"
staging="$(mktemp -d "$base/staging.XXXXXXXX")"
tmp=''
backup=''
changed=0
complete=0
finish(){
    if [[ "$changed" == 1 && "$complete" != 1 ]]; then
        if [[ -d "$target" && ! -e "$staging/Edge" ]]; then mv "$target" "$staging/Edge"; fi
        if [[ -d "$backup/Edge" && ! -e "$target" ]]; then mv "$backup/Edge" "$target"; fi
    fi
    if [[ -n "$tmp" && -f "$tmp" ]]; then rm -f "$tmp"; fi
    if [[ -d "$staging" ]]; then rm -rf "$staging"; fi
}
trap finish EXIT
mkdir "$staging/Edge"
for file in icon.png manifest.json forms.js inline.js login.js generator.js save.js worker.js panel.js panel.html; do
    cp "Edge/$file" "$staging/Edge/"
done
(cd "$staging" && shasum -a 256 -c - <<'HASHES'
1822350bded4dec89b54f39f8449c6b300f6ca734896c55e059e7bf7aeaf4f97  Edge/forms.js
a37cf4ea5d54e6730ce30bf193e8342537ac7533c34cdacbd0062c8263df7f10  Edge/generator.js
f9b3a0cbd2573da935e5cd7dd0ffa4749d760cfbecd4520d86b507f18c8b382f  Edge/icon.png
4866b043d51d3671c30a96e4c7a42c4772316eb0715359637b29de1f39490f13  Edge/inline.js
316eecfd48f382a66b03b038aa957d50a5f7d5c1684699adbaa7d1afa4c67c5a  Edge/login.js
19ddbd9c204aff456a73c4f219220ba00503641ea3809be13af1d885fdb12ea8  Edge/manifest.json
7d2ca6a453cf2bb0b3c37ba711a24c3d03d46892eb5518cf1cad03da8e878ba8  Edge/panel.html
396179ada84b58955c953e3e1fdc83a2cac5ed80d179c38a3ca74269bd50466f  Edge/panel.js
dbab80bca72f778e39904bb0621163bb29f968f355a1825646193b64a899c11b  Edge/save.js
e2580527012e12c41f3456c496a13887bd612248d2d8d4cef796ac03b655bdfb  Edge/worker.js
HASHES
) || die '扩展文件不完整或校验失败，请重新下载。'
tmp="$(mktemp "$hosts/.cove.XXXXXXXX")"
cat > "$tmp" <<'JSON'
{"name":"local.cove.fill","description":"Cove KDBX for Microsoft Edge","path":"","type":"stdio","allowed_origins":["chrome-extension://ejfembelbfjifkeojgenljjlebmfemhh/"]}
JSON
plutil -replace path -string "$bin" "$tmp"
plutil -convert json "$tmp"
[[ "$(plutil -extract path raw "$tmp")" == "$bin" ]] || die '本机助手路径校验失败。'
if [[ -d "$target" || -f "$manifest" ]]; then
    backup="$(mktemp -d "$base/rollback.XXXXXXXX")"
    if [[ -f "$manifest" ]]; then cp "$manifest" "$backup/"; fi
    if [[ -d "$target" ]]; then mv "$target" "$backup/Edge"; fi
    echo "已有配置备份在 $backup"
fi
changed=1
mv "$staging/Edge" "$target"
mv -f "$tmp" "$manifest"
complete=1
echo '已安装 Cove 4.10.1 本机助手和扩展文件。'
echo '打开 Edge 的 edge://extensions，开启开发人员模式，选择「加载解压缩的扩展」，选取以下文件夹。'
echo "$target"
echo '如果已从该目录加载，请点「重新加载」。刷新已打开的网页后生效。'
if [[ -t 1 ]]; then open -R "$target" || true; fi
