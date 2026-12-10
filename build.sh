#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
feishu="${1:-/Applications/Lark.app}"
archive="$feishu/Contents/Frameworks/Lark Framework.framework/Versions/Current/Resources/webcontent/messenger.asar"
app="build/lark-wechatUI.app"
mkdir -p "$app/Contents/MacOS"
python3 Tools/prepare_assets.py "$archive" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
swiftc -O -parse-as-library Sources/FeishuAvatarSettings.swift -o "$app/Contents/MacOS/FeishuAvatarSettings"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Built %s\n' "$app"
