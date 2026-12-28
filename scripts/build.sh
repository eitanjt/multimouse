#!/bin/zsh
# Builds dist/MultiMouse.app with the CLI inside it.
set -euo pipefail
cd "${0:A:h}/.."
VERSION=$(<VERSION)
ARCHS=(); [[ -n "${UNIVERSAL:-}" ]] && ARCHS=(--arch arm64 --arch x86_64)
swift build -c release $ARCHS
BIN=$(swift build -c release $ARCHS --show-bin-path)
APP=dist/MultiMouse.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/MultiMouseApp" "$APP/Contents/MacOS/MultiMouse"
cp "$BIN/multimouse" "$APP/Contents/Helpers/multimouse"
strip -S -x "$APP/Contents/MacOS/MultiMouse" "$APP/Contents/Helpers/multimouse" # no paths of the build machine
cp assets/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.multimouse.app</string>
<key>CFBundleName</key><string>MultiMouse</string>
<key>CFBundleExecutable</key><string>MultiMouse</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
# A real identity keeps the macOS permissions across rebuilds; ad-hoc signing ("-") loses them every time.
ID=${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/[0-9]+\)/{print $2; exit}')}
FLAGS=(); [[ -n "${SIGN_KEYCHAIN:-}" ]] && FLAGS+=(--keychain "$SIGN_KEYCHAIN")
[[ -n "${HARDENED:-}" ]] && FLAGS+=(--options runtime --timestamp)
codesign -f -s "${ID:--}" $FLAGS "$APP/Contents/Helpers/multimouse"
codesign -f -s "${ID:--}" $FLAGS "$APP"
echo "built $PWD/$APP"
