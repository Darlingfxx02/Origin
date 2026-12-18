#!/usr/bin/env bash
# The app and its nested library must share the same identity across upgrades.
set -euo pipefail
target="${1:?missing signing target}"
identity="${ORIGIN_SIGN_IDENTITY:--}"
pin="$(dirname "$0")/../release-signer.sha1"
if [[ -f "$pin" ]]; then
  identity="$(cat "$pin")"
  [[ "$identity" =~ ^[0-9a-fA-F]{40}$ ]] || { echo "Invalid release certificate fingerprint" >&2; exit 1; }
fi
if [[ "$identity" == - ]]; then
  echo 'Local development build. macOS may request Accessibility access again.' >&2
  codesign --force --sign - --timestamp=none "$target"
else
  [[ "$identity" =~ ^[0-9a-fA-F]{40}$ ]] || { echo 'Set ORIGIN_SIGN_IDENTITY to the exact certificate fingerprint.' >&2; exit 1; }
  codesign --force --sign "$identity" --timestamp=none "$target"
  codesign --verify --strict -R="certificate leaf = H\"$identity\"" "$target"
  if [[ "$target" == *.app ]]; then
    dr="$(codesign -d -r- "$target" 2>&1 | sed -n 's/^designated => //p')"
    [[ -n "$dr" && "$dr" == *'app.origin.spotifyimport'* && "$dr" != *cdhash* ]] ||
      { echo 'Unexpected signature requirement in Origin.app' >&2;exit 1; }
    codesign --verify --strict -R="$dr" "$target"
  fi
fi
