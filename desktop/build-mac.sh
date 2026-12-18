#!/usr/bin/env bash
# Build the universal UI and bundle the native Apple Silicon adapter and preview audio.
set -euo pipefail
export RUSTFLAGS="--remap-path-prefix=$HOME=/build"
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 ]] || { echo "Apple Silicon required" >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=14.0
: "$VITE_SPOTIFY_CLIENT_ID"
[[ "$VITE_SPOTIFY_CLIENT_ID" =~ ^[a-zA-Z0-9]{32}$ ]] || { echo "Invalid public Spotify client ID" >&2; exit 1; }
FFMPEG="${FFMPEG:-ffmpeg}"
command -v "$FFMPEG" >/dev/null || { echo "ffmpeg required" >&2; exit 1; }
dest="$PWD/desktop/dist"
gen="$PWD/desktop/generated"
mkdir -p "$dest" "$gen"
work=$(mktemp -d "$dest/package.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
bash desktop/platform/mac.sh "$gen"
export DYLD_LIBRARY_PATH="$gen"
cargo test --manifest-path desktop/Cargo.toml --release --locked
cargo build --manifest-path desktop/Cargo.toml --release --locked
unset DYLD_LIBRARY_PATH
bundle="$work/Origin.app"
contents="$bundle/Contents"
res="$contents/Resources"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$res/Preview"
cp desktop/target/release/Origin "$contents/MacOS/"
cp "$gen/libOriginKit.dylib" "$contents/Frameworks/"
cp macOS/Info.plist "$contents/"
cp macOS/Origin.icns catalog/replacements.json "$res/"
printf '%s' "$VITE_SPOTIFY_CLIENT_ID" >"$res/client.txt"
for i in {1..11}; do
  "$FFMPEG" -loglevel error -f lavfi -i "sine=frequency=$((176+i*12)):duration=16" \
    -metadata "title=Origin Preview $i" -metadata artist=Origin -metadata 'album=Origin Preview' \
    -q:a 7 "$res/Preview/Test-$i.mp3"
done
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"
ditto -c -k --norsrc --noextattr --keepParent "$bundle" "$work/Origin-Mac.zip"
if [ -d "$dest/Origin.app" ]; then mv "$dest/Origin.app" "$work/old.app"; fi
mv "$bundle" "$dest/"
mv "$work/Origin-Mac.zip" "$dest/"
echo "$dest/Origin-Mac.zip"
bash desktop/installer/dmg.sh
