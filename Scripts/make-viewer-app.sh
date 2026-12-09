#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/ModuleCache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/ModuleCache}"
swift build --disable-sandbox --build-system native -c release --product SillViewer
app='.build/Sill Viewer.app'
stage='.build/Sill Viewer.stage.app'
rm -rf "$stage"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp .build/release/SillViewer "$stage/Contents/MacOS/SillViewer"
cp Packaging/Viewer/Info.plist "$stage/Contents/Info.plist"
printf 'APPL????' > "$stage/Contents/PkgInfo"
identity="${SILL_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: / { print $2; exit }' || true)}"
if [ -z "$identity" ]; then identity='-'; echo 'warning: signing Sill Viewer ad hoc' >&2; fi
codesign --force --options runtime --timestamp=none --entitlements Packaging/SillDebug.entitlements --sign "$identity" "$stage"
codesign --verify --strict "$stage"
rm -rf "$app"
mv "$stage" "$app"
echo "Built $app"
