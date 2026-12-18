#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
venv="$PWD/desktop/generated/dmgbuild"
if ! [ -x "$venv/bin/dmgbuild" ] || ! cmp -s desktop/installer/requirements.txt "$venv/requirements.txt"; then
  python3 -m venv "$venv"
  "$venv/bin/python" -m pip install --disable-pip-version-check --require-hashes -r desktop/installer/requirements.txt
  cp desktop/installer/requirements.txt "$venv/"
fi
out="$PWD/desktop/dist"
test -f "$out/Origin.app/Contents/MacOS/Origin"
tmp=$(mktemp -d "$out/disk.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
"$venv/bin/dmgbuild" -s desktop/installer/dmg.py Origin "$tmp/Origin-Mac.dmg"
hdiutil verify -quiet "$tmp/Origin-Mac.dmg"
mv "$tmp/Origin-Mac.dmg" "$out/"
echo "$out/Origin-Mac.dmg"
