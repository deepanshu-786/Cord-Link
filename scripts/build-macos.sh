#!/bin/bash
set -euo pipefail
# A developer build, not a notarized release.
cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ]; then echo "Run on a Mac with Xcode 26 or newer." >&2; exit 1; fi
if ! xcodebuild -version >/dev/null 2>&1; then echo "Install/select Xcode 26+ first." >&2; exit 1; fi
if ! command -v pkg-config >/dev/null; then echo "Homebrew dependency required: brew install pkgconf libmtp" >&2; exit 1; fi
mkdir -p build
xcrun clang++ -std=c++17 -O3 -Wall -Wextra -Wpedantic -mmacosx-version-min=14.0 engine/main.cpp -o build/cord-engine
if ! pkg-config --exists libmtp; then
 echo "MTP dependency is missing. Install with brew install libmtp." >&2
 exit 1
fi
# pkg-config emits compiler/linker flags from the installed official library.
# shellcheck disable=SC2046
xcrun clang++ -std=c++17 -O3 -Wall -Wextra -Wpedantic -mmacosx-version-min=14.0 $(pkg-config --cflags libmtp) engine/mtp.cpp $(pkg-config --libs libmtp) -o build/cord-mtp
swift build --package-path macos -c release
app="build/Cord Link.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build --package-path macos -c release --show-bin-path)/CordLink" "$app/Contents/MacOS/CordLink"
cp build/cord-engine build/cord-mtp "$app/Contents/Resources/"
# Optional: supply an official SDK Platform Tools adb downloaded by the owner.
# No ADB binary from a proprietary third-party app is copied.
if [ -n "${ADB_PATH:-}" ]; then
 test -x "$ADB_PATH"
 cp "$ADB_PATH" "$app/Contents/Resources/adb"
fi
cp macos/Info.plist "$app/Contents/Info.plist"
# Build an original monochrome connector icon using macOS AppKit, without
# external artwork or a tinted glass asset.
xcrun swift scripts/icon.swift "$app/Contents/Resources/CordLink.icns"
codesign --force --sign - "$app/Contents/Resources/cord-engine"
codesign --force --sign - "$app/Contents/Resources/cord-mtp"
if [ -f "$app/Contents/Resources/adb" ]; then codesign --force --sign - "$app/Contents/Resources/adb"; fi
./scripts/embed-finder-provider.sh "$app"
codesign --force --sign - "$app"
codesign --verify --verbose=2 "$app"
echo "Built: $app (local developer build; depends on the installed libmtp runtime)"
