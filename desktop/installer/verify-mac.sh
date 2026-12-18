#!/bin/bash
# Keep the Finder window closed. Inspect its layout and a real copy of the app.
set -euo pipefail
cd "$(dirname "$0")/../.."
image="${1:-desktop/dist/Origin-Mac.dmg}"
tmp="$(mktemp -d)"
mount="$tmp/volume"
mkdir "$mount"
attached=no
trap 'if [ "$attached" = yes ]; then hdiutil detach -quiet "$mount" || exit 1; fi; rm -rf "$tmp/Origin.app"; rmdir "$mount" "$tmp"' EXIT
hdiutil verify -quiet "$image"
hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$mount" "$image" -quiet
attached=yes
test "$(readlink "$mount/Applications")" = /Applications
test -s "$mount/.background.tiff"
desktop/generated/dmgbuild/bin/python - "$mount" <<'PY'
from ds_store import DSStore
from pathlib import Path
import sys
root = Path(sys.argv[1])
assert sorted(x.name for x in root.iterdir() if not x.name.startswith(".")) == ["Applications","Origin.app"]
with DSStore.open(str(root/".DS_Store"), "r") as db:
    assert tuple(db["Applications"]["Iloc"]) == (425,165)
    assert tuple(db["Origin.app"]["Iloc"]) == (143,165)
    assert db["."]["icvp"]["backgroundType"] == 2
    print("Finder layout OK",db["."]["bwsp"]["WindowBounds"])
PY
ditto "$mount/Origin.app" "$tmp/Origin.app"
codesign --verify --strict --deep "$tmp/Origin.app"
cmp "$tmp/Origin.app/Contents/MacOS/Origin" desktop/dist/Origin.app/Contents/MacOS/Origin
hdiutil detach -quiet "$mount"
attached=no
"$tmp/Origin.app/Contents/MacOS/Origin" --check-public
