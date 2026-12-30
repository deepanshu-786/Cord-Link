#!/bin/bash
# Standalone personal development DMG. Does not install into /Applications,
# change Gatekeeper, start adb, or overwrite an existing output.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo "Native SwiftUI requires macOS + Xcode." >&2; exit 1; }
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' macos/Info.plist)
output="${1:-$PWD/build/Cord Link $version.dmg}"
[[ ! -e "$output" ]] || { echo "Output already exists: $output" >&2; exit 1; }
usb="$(brew --prefix libusb)"
mtp="$(brew --prefix libmtp)"
adb="${ADB_PATH:-$(command -v adb)}"
test -x "$adb"
export ADB_PATH="$adb"
./scripts/build-macos.sh
app="build/Cord Link.app"
res="$app/Contents/Resources"
fr="$app/Contents/Frameworks"
mkdir -p "$fr" "$res/Notices"
mtp_src="$mtp/lib/libmtp.9.dylib"
usb_src="$usb/lib/libusb-1.0.0.dylib"
cp -L "$mtp_src" "$fr/libmtp.9.dylib"
cp -L "$usb_src" "$fr/libusb-1.0.0.dylib"
chmod u+w "$fr/"*.dylib
mtp_id="$(otool -D "$mtp_src" | sed -n '2p')"
usb_id="$(otool -D "$usb_src" | sed -n '2p')"
install_name_tool -id '@loader_path/libmtp.9.dylib' "$fr/libmtp.9.dylib"
install_name_tool -id '@loader_path/libusb-1.0.0.dylib' "$fr/libusb-1.0.0.dylib"
install_name_tool -change "$usb_id" '@loader_path/libusb-1.0.0.dylib' "$fr/libmtp.9.dylib"
install_name_tool -change "$mtp_id" '@loader_path/../Frameworks/libmtp.9.dylib' "$res/cord-mtp"
# A local Homebrew bottle can require a newer OS than the app source does.
# Never advertise compatibility below the actual installed native libraries.
minimum="$(python3 - "$mtp_src" "$usb_src" <<'PY'
import subprocess,re,sys
versions=[(14,0)]
for path in sys.argv[1:]:
    result=subprocess.check_output(["otool","-l",path],text=True)
    for value in re.findall(r"^\s+minos\s+(\d+(?:\.\d+){0,2})", result,re.M):
        versions.append(tuple(map(int,value.split("."))))
v=max(versions)
print(".".join(map(str,v)))
PY
)"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $minimum" "$app/Contents/Info.plist"
cp "$mtp/COPYING" "$res/Notices/libmtp-COPYING.txt"
cp "$usb/COPYING" "$res/Notices/libusb-COPYING.txt"
cp "$mtp/AUTHORS" "$res/Notices/libmtp-AUTHORS.txt"
cp "$usb/AUTHORS" "$res/Notices/libusb-AUTHORS.txt"
adb_dir="$(python3 -c 'from pathlib import Path;import sys;print(Path(sys.argv[1]).resolve().parent)' "$adb")"
test -f "$adb_dir/NOTICE.txt" && cp "$adb_dir/NOTICE.txt" "$res/Notices/Android-Platform-Tools-NOTICE.txt"
cat > "$res/Notices/Third-Party.txt" <<'EOF'
Personal developer build for the owner of this Mac, not a public redistribution.
Official Android SDK Platform Tools: https://developer.android.com/tools/releases/platform-tools
Android source: https://android.googlesource.com/platform/packages/modules/adb/
libmtp: https://github.com/libmtp/libmtp
libusb: https://github.com/libusb/libusb
libmtp and libusb are dynamically linked under LGPL.
Library copies are relocatable and independently replaceable.
See accompanying license and notice files.
EOF
for f in "$fr/"*.dylib "$res/cord-engine" "$res/cord-mtp" "$res/adb"; do codesign --force --sign - "$f"; done
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
"$res/adb" version
stage="$(mktemp -d "$PWD/build/dmg-stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Cord Link.app"
ln -s /Applications "$stage/Applications"
cat > "$stage/Read Me.txt" <<EOF
Cord Link $version — Developer Preview
For $(uname -m) Macs with macOS $minimum or later.
Drag Cord Link into Applications. Local ad-hoc signed build; not Apple notarized.
Light, Dark and Custom themes: click Appearance to select a theme, edit gradients, or choose a local wallpaper.
Connect Android using a USB data cable; choose MTP with File Transfer enabled or ADB with USB debugging and phone approval.
No Android companion application or subscription is needed.
Drag files or whole folders from Finder into the Android pane, or between panes. ADB/MTP folder trees are scanned, copied into unique staging folders and renamed only on success; live progress reports percent and Mbps/Gbps. Choose Enable direct drag, authorize the Cord Link Finder location if macOS asks, then drag Android rows out from Cord Link. Native mount is read-only; the normal app has free read/write. Physical MTP and comparative speed benchmarks remain outstanding.
EOF
hdiutil create -volname "Cord Link" -srcfolder "$stage" -format UDZO -fs HFS+ "$output"
hdiutil verify "$output"
shasum -a 256 "$output"
