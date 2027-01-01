#!/bin/zsh
# Builds build/NotchFPS.app from scratch and runs the self-test.
#   ./build.sh         build the app
#   ./build.sh --zip   also pack dist/NotchFPS-<version>.zip for a GitHub release
# Needs only the free Command Line Tools: xcode-select --install
set -euo pipefail
cd "${0:A:h}"

if [[ "$(uname -m)" != arm64 ]]; then echo "NotchFPS needs a Mac with Apple Silicon" >&2; exit 1; fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Swift compiler not found. Install the free tools first: xcode-select --install" >&2; exit 1
fi

APP=build/NotchFPS.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# -file-prefix-map keeps the builder's folder names out of the binary
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 -file-prefix-map "$PWD=." \
    main.swift -o "$APP/Contents/MacOS/NotchFPS"
strip -x "$APP/Contents/MacOS/NotchFPS"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns LICENSE "$APP/Contents/Resources/"
xattr -cr "$APP"
# Ad-hoc signature: enough to run, but it is not an Apple Developer signature
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
"$APP/Contents/MacOS/NotchFPS" --selftest
echo "Built $APP"

if [[ "${1:-}" == "--zip" ]]; then
    VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
    ZIP="NotchFPS-$VERSION.zip"
    mkdir -p dist
    rm -f "dist/$ZIP"
    (cd build && zip -qryX "../dist/$ZIP" NotchFPS.app)
    (cd dist && shasum -a 256 "$ZIP" | tee "$ZIP.sha256")
    echo "Packed dist/$ZIP"
fi
