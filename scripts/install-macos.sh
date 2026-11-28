#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$root/scripts/build-macos.sh"

destination="$HOME/Applications/Threadboard.app"
mkdir -p "$(dirname "$destination")"
stage="$(mktemp -d "$HOME/Applications/.threadboard.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$root/dist/Threadboard.app" "$stage/Threadboard.app"

if [[ -e "$destination" || -L "$destination" ]]; then
  existing=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist" 2>/dev/null || true)
  if [[ -L "$destination" || "$existing" != dev.threadboard.app ]]; then
    echo "An unrelated item is already installed at $destination." >&2
    exit 1
  fi
  mv "$destination" "$stage/previous.app"
fi
if ! mv "$stage/Threadboard.app" "$destination"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
  exit 1
fi

codesign --verify --strict "$destination"
printf 'Installed %s\n' "$destination"
open "$destination"
