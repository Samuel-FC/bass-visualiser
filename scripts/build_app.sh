#!/usr/bin/env bash
# Builds "Bass visualiser.app" into dist/ from the SwiftPM package (no Xcode project needed).
#
# Environment:
#   CONFIG         release (default) | debug
#   ARCHS          "arm64 x86_64" (default, universal) — e.g. ARCHS=arm64 for a fast local build
#   VERSION        marketing version; default: latest vX.Y.Z git tag, else 0.1.0
#   BUILD_NUMBER   default: git commit count
#   SIGN_IDENTITY  codesign identity; default "-" (ad-hoc). Use "Developer ID Application: …" for releases.
#   DIST           output directory (default: dist)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Bass visualiser"
EXECUTABLE="BassVisualiser"
MIN_MACOS="14.0"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
DIST="${DIST:-$ROOT/dist}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SWIFT="$ROOT/scripts/swiftw"

# Prefer Apple's git: bash (unlike zsh) doesn't fall through to the next PATH entry when the first
# `git` can't execute (e.g. a stale Intel-only /usr/local/bin/git on Apple silicon without Rosetta).
GIT=git
if [[ -x /usr/bin/git ]] && /usr/bin/git --version >/dev/null 2>&1; then GIT=/usr/bin/git; fi

if [[ -z "${VERSION:-}" ]]; then
  VERSION="$("$GIT" describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || true)"
  VERSION="${VERSION#v}"
  VERSION="${VERSION:-0.1.0}"
fi
BUILD_NUMBER="${BUILD_NUMBER:-$("$GIT" rev-list --count HEAD 2>/dev/null || echo 1)}"

echo "==> Bass visualiser $VERSION ($BUILD_NUMBER) — $CONFIG — [$ARCHS]"

slices=()
for arch in $ARCHS; do
  triple="${arch}-apple-macosx${MIN_MACOS}"
  echo "==> swift build ($arch)"
  "$SWIFT" build -c "$CONFIG" --triple "$triple" --product "$EXECUTABLE"
  bin_dir="$("$SWIFT" build -c "$CONFIG" --triple "$triple" --show-bin-path)"
  slices+=("$bin_dir/$EXECUTABLE")
done

if [[ ! -f packaging/AppIcon.icns ]]; then
  "$ROOT/scripts/make_icon.sh"
fi

APP="$DIST/$APP_NAME.app"
echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

lipo -create "${slices[@]}" -output "$APP/Contents/MacOS/$EXECUTABLE"
cp packaging/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Copy SwiftPM resource bundles, if any target ever declares resources.
for slice in "${slices[@]}"; do
  for bundle in "$(dirname "$slice")"/*.bundle; do
    [[ -e "$bundle" ]] || continue
    cp -R "$bundle" "$APP/Contents/Resources/"
  done
  break
done

echo "==> Signing (${SIGN_IDENTITY})"
sign_args=(--force --options runtime --entitlements packaging/BassVisualiser.entitlements --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  sign_args+=(--timestamp=none)
else
  sign_args+=(--timestamp)
fi
codesign "${sign_args[@]}" "$APP"
codesign --verify --strict "$APP"

echo "==> $(lipo -archs "$APP/Contents/MacOS/$EXECUTABLE") → $APP"
