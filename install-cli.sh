#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="$(cd .. && pwd)/Cove.app"
codesign --verify --strict --deep "$app"
mkdir -p "$HOME/.local/bin"
src="$app/Contents/MacOS/Cove"
dst="$HOME/.local/bin/cove"
if [[ -e "$dst" || -L "$dst" ]]; then
  [[ -L "$dst" && "$(readlink "$dst")" == "$src" ]] || { echo "保留已存在的其他 cove 命令"; exit 1; }
else
  ln -s "$src" "$dst"
fi
"$dst" --help
if [[ "${1:-}" == "--link-homebrew" ]]; then
  for name in cove; do
    path="/opt/homebrew/bin/$name"
    if [[ -e "$path" || -L "$path" ]]; then
      [[ -L "$path" && "$(readlink "$path")" == "$src" ]] || { echo "保留其他程序的入口 $path"; exit 1; }
    else
      ln -s "$src" "$path"
    fi
  done
fi
