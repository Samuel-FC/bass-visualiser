#!/usr/bin/env bash
# Regenerates packaging/AppIcon.icns from scripts/make_icon.swift.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p .build/tools
swiftc -O scripts/make_icon.swift -o .build/tools/make_icon
.build/tools/make_icon packaging/AppIcon.iconset
iconutil -c icns packaging/AppIcon.iconset -o packaging/AppIcon.icns
rm -rf packaging/AppIcon.iconset
echo "==> packaging/AppIcon.icns"
