#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$1"
id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
ext="$app/Contents/PlugIns/CordLinkMountedProvider.appex"
mkdir -p "$ext/Contents/MacOS"
python3 - "$ext" "$id" <<'PY'
import plistlib,sys
from pathlib import Path
d=Path(sys.argv[1]);ident=sys.argv[2]
with (d/"Contents/Info.plist").open("wb") as f:
    plistlib.dump({"CFBundleVersion":"1","CFBundleShortVersionString":"0.8.0","LSMinimumSystemVersion":"14.0","CFBundlePackageType":"XPC!","CFBundleExecutable":"CordLinkMountedProvider","CFBundleIdentifier":ident+".provider","CFBundleName":"Cord Link Android Storage","NSExtension":{"NSExtensionPointIdentifier":"com.apple.fileprovider-nonui","NSExtensionPrincipalClass":"CordLinkMountedProvider","NSExtensionFileProviderSupportsEnumeration":True}},f)
PY
ent="$(mktemp "$PWD/build/finder-provider-entitlements.XXXXXX")"
trap 'rm -f "$ent"' EXIT
cat > "$ent" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
XML
swiftc -swift-version 5 -O -parse-as-library -emit-executable -Xlinker -e -Xlinker _NSExtensionMain -framework FileProvider macos/Sources/CordLink/MountBridgeProtocol.swift macos/FinderProvider/*.swift -o "$ext/Contents/MacOS/CordLinkMountedProvider"
codesign --force --sign - --entitlements "$ent" "$ext"
