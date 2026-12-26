#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/common.sh

app=${1:-../Cove.app}
dest="$app/Contents"
# Refuse to sign an incremental build that would retain previously bundled artwork.
if [[ -e "$dest/Resources/Brands" || -L "$dest/Resources/Brands" ]]; then
    echo '目标含旧版网站图标，请指定新的输出路径，例如 ./build.sh ./build/Cove.app。' >&2
    exit 1
fi
prepare_worker
mkdir -p "$dest/MacOS"
swiftc -O -j 4 "${core_sources[@]}" "${app_sources[@]}" -o "$dest/MacOS/Cove"
stage_worker "$dest/Resources"
cp Resources/Info.plist "$dest/"
cp Resources/Cove.icns "$dest/Resources/"
codesign -fs - --options runtime --entitlements Resources/Automation.plist "$app"
codesign --verify --deep --strict "$app"
