#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
app="build/lark-wechatUI.app"
stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/lark-wechatUI.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$resources/Recipes" "$resources/Rebase"
cp Tools/recipes*.json "$resources/Recipes/"
ditto Tools/Rebase "$resources/Rebase"
cp Resources/AppIcon.icns "$resources/"
cp Info.plist "$bundle/Contents/Info.plist"
swiftc -O -parse-as-library Sources/FeishuAvatarSettings.swift -o "$bundle/Contents/MacOS/FeishuAvatarSettings"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
mkdir -p build
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
mv "$bundle" "$app"
printf 'Built %s\n' "$app"
