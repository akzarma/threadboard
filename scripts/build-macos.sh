#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  echo 'Building the app bundle requires macOS and Xcode Command Line Tools.' >&2
  exit 1
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
xcrun --find swift >/dev/null
swift build --configuration release
bin="$(swift build --configuration release --show-bin-path)"

mkdir -p dist
stage="$(mktemp -d "$root/dist/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Threadboard.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin/Threadboard" "$bundle/Contents/MacOS/Threadboard"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
install -m 644 Resources/Threadboard.icns "$bundle/Contents/Resources/Threadboard.icns"

# Set THREADBOARD_SIGNING_IDENTITY to a Developer ID identity for a distributable build.
codesign --force --timestamp=none --sign "${THREADBOARD_SIGNING_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"
output="$root/dist/Threadboard.app"
if [[ -e "$output" ]]; then
  mv "$output" "$stage/previous.app"
fi
if ! mv "$bundle" "$output"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$output"; fi
  exit 1
fi
printf 'Built %s\n' "$output"
