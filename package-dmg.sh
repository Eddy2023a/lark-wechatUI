#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
app="build/lark-wechatUI.app"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
ditto "$app" "$stage/lark-wechatUI.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "lark-wechatUI" -srcfolder "$stage" -format UDZO -ov "build/lark-wechatUI-$version-macOS-arm64.dmg"
