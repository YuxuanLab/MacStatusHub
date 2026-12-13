#!/bin/bash
source "$(dirname "$0")/toolchain.sh"
app="$PWD/dist/状态中心.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/Hub.iconset
if [[ ! -e .build/Hub.icns || scripts/icon.swift -nt .build/Hub.icns || Sources/Brand.swift -nt .build/Hub.icns ]]; then
    swiftc -sdk "$SDKROOT" -parse-as-library Sources/Brand.swift scripts/icon.swift -o .build/icon-builder
    .build/icon-builder .build/Hub.iconset
    iconutil -c icns .build/Hub.iconset -o .build/Hub.icns
fi
./scripts/compile.sh Sources/*.swift -o .build/MacStatusHub
strip -S -x .build/MacStatusHub
install -m 755 .build/MacStatusHub "$app/Contents/MacOS/MacStatusHub"
cp Resources/Info.plist "$app/Contents/"
cp .build/Hub.icns "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/Notices"
cp Resources/Notices/{AgentSpeed-MIT.txt,Zstandard.txt,Zstandard.md,NOTICE.txt} LICENSE "$app/Contents/Resources/Notices/"
plutil -lint "$app/Contents/Info.plist"
codesign --force --timestamp=none --options runtime --sign - "$app"
codesign --verify --deep --strict "$app"
du -sh "$app"
