#!/usr/bin/env bash
# Builds Nudge.app: universal release build (Apple silicon and Intel) → app bundle → signing.
# Output: <repo>/build/Nudge.app
#
# Build location
#   The running Nudge may be .build/release/Nudge, so build separately in .build-app to avoid overwriting that file.
#   NUDGE_SCRATCH_PATH changes it.
#
# Signing identity
#   1) NUDGE_SIGN_IDENTITY if set (name or SHA-1).
#   2) Otherwise the first "Apple Development" certificate in this Mac's keychain.
#      The signature is stable, so macOS sees rebuilds as the same app and does not ask for notification permission again.
#   3) Failing that, ad-hoc ("-"). The signature changes with every build, so notification permission may be asked for again.
#   List the available identities with `security find-identity -v -p codesigning`.
#   NUDGE_SIGN_TIMESTAMP=1 adds Apple's secure timestamp, which notarisation requires (needs a network connection).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build"
APP="$OUT/Nudge.app"
SCRATCH="${NUDGE_SCRATCH_PATH:-$ROOT/.build-app}"
BUNDLE_ID="uk.dokalab.nudge"
IDENTITY="${NUDGE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk '/"Apple Development: / { print $2; exit }')"
fi
IDENTITY="${IDENTITY:--}"
TIMESTAMP="--timestamp=none"
if [[ "${NUDGE_SIGN_TIMESTAMP:-}" == "1" ]]; then
  TIMESTAMP="--timestamp"
fi

# The version is read from one place, AppConfig.version.
VERSION="$(sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' "$ROOT/Sources/NotifierCore/AppConfig.swift" | head -n 1)"
if [[ -z "$VERSION" ]]; then
  echo "Could not read AppConfig.version" >&2
  exit 1
fi

# Universal: one build per architecture, joined with lipo below. Each has its own scratch folder,
# because some toolchains put the products of every architecture in the same place.
for ARCH in arm64 x86_64; do
  swift build --package-path "$ROOT" --scratch-path "$SCRATCH/$ARCH" -c release --arch "$ARCH" --product Nudge
done
ARM_DIR="$(swift build --package-path "$ROOT" --scratch-path "$SCRATCH/arm64" -c release --arch arm64 --show-bin-path)"
INTEL_DIR="$(swift build --package-path "$ROOT" --scratch-path "$SCRATCH/x86_64" -c release --arch x86_64 --show-bin-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$ARM_DIR/Nudge" "$INTEL_DIR/Nudge" -output "$APP/Contents/MacOS/Nudge"
lipo "$APP/Contents/MacOS/Nudge" -verify_arch arm64
lipo "$APP/Contents/MacOS/Nudge" -verify_arch x86_64
# App icon (purple tile + white bell). To redraw it: swift scripts/make-icon.swift Support/AppIcon.icns
cp "$ROOT/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>${BUNDLE_ID}</string>
	<key>CFBundleName</key>
	<string>Nudge</string>
	<key>CFBundleDisplayName</key>
	<string>Nudge</string>
	<key>CFBundleExecutable</key>
	<string>Nudge</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${VERSION}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSHumanReadableCopyright</key>
	<string>Copyright 2026 DokaLab.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# The bundle id comes from CFBundleIdentifier in Info.plist.
codesign --force --deep --options runtime "$TIMESTAMP" --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

if [[ "$IDENTITY" == "-" ]]; then
  echo "Built with an ad-hoc signature. Rebuilding may ask for notification permission again."
else
  echo "Built with a stable signature: $(codesign -dv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/ { print "team " $2 }')"
fi
echo "Version: $VERSION"
echo "Created: $APP"
echo "LaunchAgent ProgramArguments: $APP/Contents/MacOS/Nudge"
