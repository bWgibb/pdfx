#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
B="$PWD/.build/native"
mkdir -p "$B"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ ! -d "$sdk" ]]; then sdk=$(xcrun --show-sdk-path); fi
common=(-swift-version 6 -target "$(uname -m)-apple-macos14.0" -sdk "$sdk" -O -whole-module-optimization)
swiftc "${common[@]}" -parse-as-library -module-name PDFCustomCore -emit-module -emit-module-path "$B/PDFCustomCore.swiftmodule" -emit-library -static -o "$B/libPDFCustomCore.a" Sources/PDFCustomCore/*.swift
common+=(-I "$B" -L "$B" -lPDFCustomCore)
case "${1:-build}" in
  unit)
    F="$(xcode-select -p)/Library/Developer/Frameworks"
    echo 'import Testing
@main struct RunTests { static func main() async { await Testing.__swiftPMEntryPoint() as Never } }' > "$B/UnitMain.swift"
    swiftc "${common[@]}" -F "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$F/../usr/lib" -plugin-path "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" -parse-as-library Tests/PDFCustomCoreTests/*.swift "$B/UnitMain.swift" -o "$B/UnitTests"
    exec "$B/UnitTests" ;;
  test)
    swiftc "${common[@]}" -parse-as-library -D APP_TESTS -module-name PDFCustomApp Sources/PDFCustomApp/*.swift Tests/Integration/*.swift -o "$B/AppTests"
    shift
    PDFX_APP_TESTS=1 exec "$B/AppTests" "$@" ;;
  build|install)
    app="$B/pdfx.app"
    mkdir -p "$app/Contents/MacOS"
    cp scripts/Info.plist "$app/Contents/"
    # Your own settings, such as the bundle identifier, replace the same keys. PDFX_NO_LOCAL=1 leaves them out.
    if [[ -f Local/Info.plist && "${PDFX_NO_LOCAL:-}" != 1 ]]; then
      python3 - "$app/Contents/Info.plist" Local/Info.plist <<'PY'
import plistlib, sys
info, local = (plistlib.load(open(path, "rb")) for path in sys.argv[1:])
with open(sys.argv[1], "wb") as file: plistlib.dump({**info, **local}, file)
PY
    fi
    mkdir -p "$app/Contents/Resources"
    cp Store/Resources/* "$app/Contents/Resources/"
    mkdir -p "$B/AppIcon.iconset"
    cp Store/Assets.xcassets/AppIcon.appiconset/*.png "$B/AppIcon.iconset/"
    iconutil -c icns "$B/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
    swiftc "${common[@]}" -parse-as-library -module-name PDFCustomApp Sources/PDFCustomApp/*.swift -o "$app/Contents/MacOS/pdfx"
    codesign --force --sign - "$app"
    codesign --verify --strict "$app"
    if [[ "${1:-build}" = install ]]; then
      mkdir -p "$HOME/Applications"
      dest="$HOME/Applications/pdfx.app"
      if [[ -e "$dest" ]]; then
        id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
        [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == "$id" ]] || { echo "$dest is a different app; move it first" >&2; exit 1; }
        mv "$dest" "$B/previous-$(date +%s).app"
      fi
      ditto "$app" "$dest"
      codesign --verify --strict "$dest"
      # Make sure macOS offers the installed app, not a build copy.
      /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
      if [[ -x Local/after-install.sh && "${PDFX_NO_LOCAL:-}" != 1 ]]; then
        Local/after-install.sh "$dest" || echo "warning: Local/after-install.sh failed" >&2
      fi
    fi ;;
  *) echo "Usage: $0 [build|unit|test|install]" >&2; exit 2 ;;
esac
