#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
B="$PWD/.build/native"
A="$B/ReaderLaunchTest.app"
# The probe runs a test build. Remove it afterwards so Spotlight, Open With and the Dock never offer it as pdfx.
cleanup() { /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$A" 2>/dev/null || true; rm -rf -- "$A"; }
cleanup
trap cleanup EXIT
mkdir -p "$A/Contents/MacOS"
cp "$B/AppTests" "$A/Contents/MacOS/AppTests"
cp scripts/Info.plist "$A/Contents/"
mkdir -p "$A/Contents/Resources"
cp Store/Resources/* "$A/Contents/Resources/"
plutil -replace CFBundleExecutable -string AppTests "$A/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.bwgibb.readerlaunchtest "$A/Contents/Info.plist"
plutil -remove CFBundleDocumentTypes "$A/Contents/Info.plist"
plutil -replace CFBundleName -string "pdfx launch test" "$A/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "pdfx launch test" "$A/Contents/Info.plist"
codesign --force --sign - "$A"
log=$(mktemp "$B/launch.XXXXXXXX")
open -n -g -W --env LAUNCH_PROBE=1 --stdout "$log" --stderr "$log" -a "$A" "$@"
cat "$log"
grep -Eq "^COLD [1-9][0-9]* true [1-9][0-9]* false $#\$" "$log"
# The bundled IBM Plex faces load from the app's Resources.
grep -Eq "^FONTS 4\$" "$log"
