#!/bin/zsh
# Makes the files of a GitHub release in dist/release. Uploads nothing.
#
# With a "Developer ID Application" certificate the app is also notarized. Store the login once:
#   xcrun notarytool store-credentials multimouse --apple-id <you> --team-id <team>
# Without one, set SIGN_ID to the identity to use ("-" for none) and, if needed, SIGN_KEYCHAIN to its keychain.
# An "Apple Development" identity puts your name and team in the app. A self-signed certificate does not, and
# as long as every release uses the same one, people keep their macOS permissions when they update. Such a build works through
# install.sh, but macOS blocks it if it is downloaded in a browser.
set -euo pipefail
cd "${0:A:h}/.."
VERSION=$(<VERSION)
[[ $(plutil -extract version raw plugins/multimouse/.claude-plugin/plugin.json) == $VERSION ]] || { echo "plugin.json and VERSION differ"; exit 1; }
DEVID=$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')
if [[ -n $DEVID ]]; then SIGN_ID=$DEVID HARDENED=1 UNIVERSAL=1 ./scripts/build.sh
elif [[ -n ${SIGN_ID:-} ]]; then UNIVERSAL=1 ./scripts/build.sh
else echo "no Developer ID certificate; set SIGN_ID to choose another identity (see the top of this script)"; exit 1; fi

OUT=dist/release; rm -rf $OUT; mkdir -p $OUT
ditto -c -k --keepParent dist/MultiMouse.app $OUT/MultiMouse.zip
if [[ -n $DEVID ]]; then
  xcrun notarytool submit $OUT/MultiMouse.zip --keychain-profile multimouse --wait
  xcrun stapler staple dist/MultiMouse.app
  ditto -c -k --keepParent dist/MultiMouse.app $OUT/MultiMouse.zip
fi
(cd $OUT && shasum -a 256 MultiMouse.zip > MultiMouse.zip.sha256)
cp plugins/multimouse/install.sh $OUT/install.sh
echo "ready: $OUT. Publish with:"
echo "  gh release create v$VERSION $OUT/* --title v$VERSION --generate-notes"
