#!/bin/bash
# Builds MarginCall.app. Usage: ./build.sh            -> ./MarginCall.app
#                            ./build.sh --install  -> also copies it to /Applications
# Environment:
#   MARGINCALL_BUILD_DIR   where intermediate products go (default ~/Library/Caches/MarginCall-build)
#   MARGINCALL_UNIVERSAL=1 build for Apple silicon and Intel in one binary (needs full Xcode)
#   MARGINCALL_VERSION     version written into the app, e.g. 1.2.0 (default: the one in Resources/Info.plist)
set -euo pipefail
cd "$(dirname "$0")"

# Build products stay out of Google Drive.
BUILD="${MARGINCALL_BUILD_DIR:-$HOME/Library/Caches/MarginCall-build}"

# The macOS 27 SDK turns @State into a macro whose plugin (SwiftUIMacros) ships only with full
# Xcode. With the command line tools alone, build against the newest pre-27 SDK instead.
# Set SDKROOT yourself to override.
DEV="$(xcode-select -p 2>/dev/null || true)"
if [ -z "${SDKROOT:-}" ] && [ -d "$DEV/SDKs" ] \
   && ! ls "$DEV/usr/lib/swift/host/plugins" 2>/dev/null | grep -q SwiftUIMacros; then
    OLD_SDK="$(ls -d "$DEV"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)"
    if [ -n "$OLD_SDK" ]; then
        export SDKROOT="$OLD_SDK"
        echo "Using $SDKROOT (no SwiftUIMacros plugin in the command line tools)"
    fi
fi

ARCHS=()
if [ "${MARGINCALL_UNIVERSAL:-}" = "1" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
swift build -c release --build-path "$BUILD" ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release --build-path "$BUILD" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

APP="$BUILD/MarginCall.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MarginCall" "$APP/Contents/MacOS/MarginCall"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -n "${MARGINCALL_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARGINCALL_VERSION" "$APP/Contents/Info.plist"
fi

if [ ! -f Resources/AppIcon.icns ]; then
    swift scripts/make-icon.swift "$BUILD/AppIcon.iconset"
    iconutil -c icns "$BUILD/AppIcon.iconset" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Hardened runtime: no code injection through DYLD_* variables, no unsigned libraries loaded.
codesign --force --options runtime --sign - "$APP" >/dev/null 2>&1 \
    || codesign --force --sign - "$APP" >/dev/null 2>&1 \
    || echo "note: ad hoc signing failed; the app still runs locally"

rm -rf ./MarginCall.app
ditto "$APP" ./MarginCall.app
echo "Built $(pwd)/MarginCall.app"

if [ "${1:-}" = "--install" ]; then
    rm -rf /Applications/MarginCall.app
    ditto "$APP" /Applications/MarginCall.app
    echo "Installed /Applications/MarginCall.app"
fi
