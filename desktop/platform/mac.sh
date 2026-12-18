#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$1"
mkdir -p "$out"
swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macos14.0 -emit-library -module-name OriginKit \
   -Xlinker -install_name -Xlinker '@rpath/libOriginKit.dylib' \
   macOS/{Queue,Spotify,SpotifyAuth,Library,Origin,Transfer,LocalMusic}.swift desktop/platform/Mac.swift \
   -o "$out/libOriginKit.dylib"
codesign --force --sign - --timestamp=none "$out/libOriginKit.dylib"
