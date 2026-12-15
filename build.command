#!/bin/zsh
set -eu
cd "${0:A:h}"
app="Agent Island.app"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
zstd="$(brew --prefix zstd)"
mkdir -p "$app/Contents/"{MacOS,Resources}
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx26.0" \
    -Xcc "-I$zstd/include" -import-objc-header Sources/Bridge.h "$zstd/lib/libzstd.a" \
    Sources/*.swift -o "$app/Contents/MacOS/AgentIsland"
cp Info.plist "$app/Contents/"
cp Resources/Island.icns Resources/{claude,codex,deepseek,gravity}.png "$app/Contents/Resources/"
cp "$zstd/LICENSE" "$app/Contents/Resources/zstd-LICENSE"
codesign --sign - "$app"
