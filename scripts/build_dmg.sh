#!/usr/bin/env bash
# Builds the universal .app (scripts/build_app.sh) and packages it into dist/BassVisualiser-<version>.dmg.
#
# Uses create-dmg (brew install create-dmg) for a drag-to-Applications window; falls back to a
# plain hdiutil image if create-dmg isn't installed.
#
# Optional signing / notarization (all must be set to notarize):
#   SIGN_IDENTITY       "Developer ID Application: Name (TEAMID)"
#   NOTARY_APPLE_ID     Apple ID email
#   NOTARY_TEAM_ID      10-character team id
#   NOTARY_PASSWORD     app-specific password
# Set SKIP_APP_BUILD=1 to package an existing dist/Bass visualiser.app.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Bass visualiser"
DIST="${DIST:-$ROOT/dist}"
APP="$DIST/$APP_NAME.app"

if [[ "${SKIP_APP_BUILD:-0}" != "1" ]]; then
  "$ROOT/scripts/build_app.sh"
fi
[[ -d "$APP" ]] || { echo "error: $APP not found" >&2; exit 1; }

VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
DMG="$DIST/BassVisualiser-$VERSION.dmg"
STAGING="$DIST/dmg-staging"

rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"

if command -v create-dmg >/dev/null 2>&1; then
  echo "==> create-dmg → $DMG"
  dmg_args=(
    --volname "$APP_NAME $VERSION"
    --volicon packaging/AppIcon.icns
    --window-pos 200 120
    --window-size 600 360
    --icon-size 110
    --icon "$APP_NAME.app" 160 170
    --hide-extension "$APP_NAME.app"
    --app-drop-link 440 170
    --no-internet-enable
  )
  # Finder layout uses AppleScript, which can fail on headless machines: retry without it.
  if ! create-dmg "${dmg_args[@]}" "$DMG" "$STAGING"; then
    echo "==> create-dmg Finder layout failed, retrying with --skip-jenkins"
    rm -f "$DMG" "$DIST"/rw.*.dmg
    create-dmg "${dmg_args[@]}" --skip-jenkins "$DMG" "$STAGING"
  fi
else
  echo "==> create-dmg not found (brew install create-dmg); using hdiutil"
  ln -s /Applications "$STAGING/Applications"
  hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING" -ov -format UDZO "$DMG"
fi
rm -rf "$STAGING"

if [[ -n "${SIGN_IDENTITY:-}" && "${SIGN_IDENTITY}" != "-" ]]; then
  echo "==> Signing DMG"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi

if [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_TEAM_ID:-}" && -n "${NOTARY_PASSWORD:-}" ]]; then
  echo "==> Notarizing"
  xcrun notarytool submit "$DMG" \
    --apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD" --wait
  xcrun stapler staple "$DMG"
fi

shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "==> $DMG"
