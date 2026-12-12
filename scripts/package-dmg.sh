#!/bin/bash
# Package a previously built public bundle with a Finder drag-and-drop layout.
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/状态中心.app"
plist="$app/Contents/Info.plist"
if [[ ! -f "$plist" ]] || ! command -v dmgbuild >/dev/null; then
    echo 'Run ./scripts/build.sh first and install dmgbuild 2.0.0 in a development environment.' >&2
    exit 1
fi
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" = 'app.macstatushub.desktop' ]]
[[ "$(lipo -archs "$app/Contents/MacOS/MacStatusHub")" = 'arm64' ]]
cmp Resources/Info.plist "$plist"
codesign --verify --strict --deep "$app"
mkdir -p .build/installer
swift scripts/dmg/Background.swift .build/installer
name="MacStatusHub-$version-arm64.dmg"
dmgbuild -s scripts/dmg/layout.json "Mac Status Hub" ".build/installer/$name"
hdiutil verify ".build/installer/$name"
mv ".build/installer/$name" "dist/$name"
(cd dist && shasum -a 256 "$name" > "$name.sha256")
printf 'Built dist/%s\n' "$name"
