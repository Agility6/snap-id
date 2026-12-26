#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/swift.sh build -c release --product SnapID
bin_dir=$(swift build -c release --show-bin-path)
app=build/SnapID.app
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin_dir/SnapID" "$app/Contents/MacOS/SnapID"

plutil -convert xml1 -o "$app/Contents/Info.plist" - <<'JSON'
{
    "CFBundleExecutable": "SnapID",
    "CFBundleIdentifier": "app.snapid.SnapID",
    "CFBundleName": "SnapID",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "0.1.0",
    "CFBundleVersion": "1",
    "LSMinimumSystemVersion": "14.0"
}
JSON

codesign --force --sign - "$app"
codesign --verify --strict --verbose "$app"
