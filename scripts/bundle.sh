#!/usr/bin/env bash
# Builds a release Sift.app in ./build.
# Set SIGN_IDENTITY to a "Apple Development: …" identity to keep Full Disk Access
# across rebuilds; the default ad-hoc signature changes every build.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Sift
BIN="$(swift build -c release --show-bin-path)/Sift"
APP="build/Sift.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sift"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Prefer a stable Apple Development identity, so macOS keeps Full Disk Access across rebuilds.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -1)
fi
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Signed with: ${SIGN_IDENTITY:-ad-hoc}"

echo "Built $APP"
