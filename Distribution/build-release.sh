#!/bin/bash
set -euo pipefail
umask 022
cd "$(dirname "$0")"
minimum=$1
case "$minimum" in 13.0|14.0|15.0) ;; *) exit 2;; esac
. Scripts/common.sh
prepare_worker
nodeBase=node-v22.24.0-darwin
echo '3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b  node-v22.24.0-darwin-arm64.tar.gz
c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741  node-v22.24.0-darwin-x64.tar.gz' | shasum -a 256 -c -
work="Release/$minimum"
dest="$work/Cove.app/Contents"
[[ ! -e "$dest" ]]
mkdir -p "$dest/MacOS"
for cpu in x64 arm64; do
    tar -xzf "$nodeBase-$cpu.tar.gz" -C "$work" "$nodeBase-$cpu/bin/node" "$nodeBase-$cpu/LICENSE"
    codesign --verify --strict "$work/$nodeBase-$cpu/bin/node"
done
cmp "$work/$nodeBase-arm64/LICENSE" "$work/$nodeBase-x64/LICENSE"
lipo -create "$work"/node-*/bin/node -output "$dest/MacOS/node"
codesign --verify --strict --all-architectures "$dest/MacOS/node"
cp "$work/$nodeBase-arm64/LICENSE" "$dest/Resources-Node-LICENSE.txt"
for cpu in arm64 x86_64; do
    swiftc -target "$cpu-apple-macos$minimum" -O -j 4 "${core_sources[@]}" "${app_sources[@]}" -o "$work/Cove-$cpu"
done
lipo -create "$work"/Cove-{arm64,x86_64} -output "$dest/MacOS/Cove"
stage_worker "$dest/Resources"
mv "$dest/Resources-Node-LICENSE.txt" "$dest/Resources/Node-LICENSE.txt"
cp Resources/Info.plist "$dest/"
plutil -replace LSMinimumSystemVersion -string "$minimum" "$dest/Info.plist"
cp Resources/Cove.icns "$dest/Resources/"
chmod -R a+rX "$work/Cove.app"
codesign -fs - --options runtime --entitlements Resources/Automation.plist "$work/Cove.app"
codesign --verify --deep --strict --all-architectures "$work/Cove.app"
otool -arch all -l "$dest/MacOS/Cove" | grep -A5 LC_BUILD_VERSION
