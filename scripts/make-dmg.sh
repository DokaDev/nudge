#!/usr/bin/env bash
# Packs build/Nudge.app into a disk image with a shortcut to Applications.
# Run scripts/bundle.sh first; the app is copied as it is, signature included.
# Output: <repo>/build/Nudge-v<version>.dmg
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Nudge.app"
if [[ ! -d "$APP" ]]; then
  echo "$APP does not exist. Run scripts/bundle.sh first." >&2
  exit 1
fi
codesign --verify --strict --deep "$APP"

VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
DMG="$ROOT/build/Nudge-v$VERSION.dmg"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP" "$STAGING/Nudge.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create -volname Nudge -srcfolder "$STAGING" -format UDZO -ov "$DMG"
hdiutil verify -quiet "$DMG"
echo "Created: $DMG"
