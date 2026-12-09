#!/bin/bash
# Installs MarginCall into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/eranto/MarginCall/main/install.sh | bash
#
# It downloads the latest release and checks it against the published checksum. When there is no
# release to download, or with --source, it builds the app from source instead, which needs the
# Xcode command line tools.
#
#   ... | bash -s -- --source      always build from source
#   ... | bash -s -- --release     only install a downloaded release, never build
#   MARGINCALL_APP_DIR=~/Applications   install somewhere other than /Applications
set -euo pipefail

usage() {
    cat <<'USAGE'
Installs MarginCall into /Applications: the latest release from GitHub, or a build from source
when there is no release to download.

  --source    always build from source (needs the Xcode command line tools)
  --release   only install a downloaded release, never build
  MARGINCALL_APP_DIR=~/Applications   install somewhere other than /Applications
USAGE
}

REPO="eranto/MarginCall"
DEST="${MARGINCALL_APP_DIR:-/Applications}"
MODE="auto"
for arg in "$@"; do
    case "$arg" in
        --source)  MODE="source" ;;
        --release) MODE="release" ;;
        -h|--help) usage; exit 0 ;;
        *) echo "install.sh: unknown option $arg" >&2; exit 2 ;;
    esac
done

die() { echo "install.sh: $*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "MarginCall is a macOS app."
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 13 ] || die "MarginCall needs macOS 13 or later (this is $(sw_vers -productVersion))."

# Checked before any download or build, so that nothing is done in vain.
if pgrep -x MarginCall >/dev/null 2>&1; then
    die "MarginCall is running. Quit it and run this again."
fi
mkdir -p "$DEST" 2>/dev/null || true
[ -d "$DEST" ] && [ -w "$DEST" ] || die "$DEST is not writable. Try: MARGINCALL_APP_DIR=~/Applications"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BUILT=""

download_release() {
    local base="https://github.com/$REPO/releases/latest/download"
    curl -fsSL -o "$TMP/MarginCall.zip" "$base/MarginCall.zip" 2>/dev/null || return 1
    curl -fsSL -o "$TMP/MarginCall.zip.sha256" "$base/MarginCall.zip.sha256" 2>/dev/null || return 1
    local expected actual
    expected="$(awk '{print $1}' "$TMP/MarginCall.zip.sha256")"
    actual="$(shasum -a 256 "$TMP/MarginCall.zip" | awk '{print $1}')"
    [ -n "$expected" ] && [ "$expected" = "$actual" ] || die "the download does not match its checksum; nothing was installed."
    mkdir -p "$TMP/release"
    ditto -x -k "$TMP/MarginCall.zip" "$TMP/release"
    [ -d "$TMP/release/MarginCall.app" ] || die "the release archive holds no MarginCall.app."
    codesign --verify --deep --strict "$TMP/release/MarginCall.app" 2>/dev/null \
        || die "the downloaded app fails its signature check; nothing was installed."
    BUILT="$TMP/release/MarginCall.app"
}

build_from_source() {
    xcode-select -p >/dev/null 2>&1 && command -v swift >/dev/null 2>&1 \
        || die "building needs the Xcode command line tools. Run: xcode-select --install"
    local src="" me="${BASH_SOURCE[0]:-}"
    # Run as a file inside a MarginCall checkout: build that checkout. Piped into bash there is no such
    # file, and the folder the reader happens to be in is never taken for the source.
    if [ -n "$me" ] && [ -f "$me" ]; then
        local here
        here="$(cd "$(dirname "$me")" && pwd)"
        if [ -f "$here/build.sh" ] && grep -q 'name: "MarginCall"' "$here/Package.swift" 2>/dev/null; then src="$here"; fi
    fi
    if [ -z "$src" ]; then
        command -v git >/dev/null 2>&1 || die "git is needed to fetch the source."
        src="$TMP/src"
        git clone --quiet --depth 1 "https://github.com/$REPO.git" "$src" || die "the source could not be fetched from github.com/$REPO."
    fi
    echo "Building MarginCall from source (about a minute)…"
    (cd "$src" && MARGINCALL_BUILD_DIR="${MARGINCALL_BUILD_DIR:-$TMP/build}" ./build.sh >"$TMP/build.log" 2>&1) \
        || { tail -30 "$TMP/build.log" >&2; die "the build failed."; }
    BUILT="$src/MarginCall.app"
}

case "$MODE" in
    release) download_release || die "no release could be downloaded from github.com/$REPO." ;;
    source)  build_from_source ;;
    auto)    if download_release; then echo "Downloaded the latest release."; else build_from_source; fi ;;
esac

[ -d "$BUILT" ] || die "no app was produced; nothing was installed."
rm -rf "$DEST/MarginCall.app"
ditto "$BUILT" "$DEST/MarginCall.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/MarginCall.app/Contents/Info.plist" 2>/dev/null || echo '?')"
echo "Installed MarginCall $VERSION in $DEST."

if ! command -v latexmk >/dev/null 2>&1 && [ ! -x /Library/TeX/texbin/latexmk ]; then
    echo "Note: latexmk was not found. MarginCall compiles with your own TeX; install MacTeX from https://tug.org/mactex/"
fi
echo "Open it with: open -a MarginCall path/to/paper"
