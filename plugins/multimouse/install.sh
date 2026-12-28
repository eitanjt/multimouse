#!/bin/sh
# Installs or updates MultiMouse.app from the latest GitHub release and links the `multimouse` command.
set -eu
BASE="${MULTIMOUSE_BASE_URL:-https://github.com/eitanjt/multimouse/releases/latest/download}"
say() { echo "multimouse: $*" >&2; }

[ "$(uname -s)" = Darwin ] || { say "this is a macOS app"; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { say "macOS 14 or later is required"; exit 1; }

if [ -n "${MULTIMOUSE_APP_DIR:-}" ]; then DIR="$MULTIMOUSE_APP_DIR"
elif [ -w /Applications ]; then DIR=/Applications
else DIR="$HOME/Applications"; fi

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
say "downloading MultiMouse"
curl -fsSL "$BASE/MultiMouse.zip" -o "$TMP/MultiMouse.zip"
curl -fsSL "$BASE/MultiMouse.zip.sha256" -o "$TMP/MultiMouse.zip.sha256"
(cd "$TMP" && shasum -a 256 -c MultiMouse.zip.sha256 >/dev/null) || { say "the download is damaged, please try again"; exit 1; }
ditto -x -k "$TMP/MultiMouse.zip" "$TMP/out"
codesign --verify --deep --strict "$TMP/out/MultiMouse.app" || { say "the app's signature is broken, not installing"; exit 1; }

mkdir -p "$DIR"
pkill -f "$DIR/MultiMouse.app/Contents/MacOS/MultiMouse" 2>/dev/null || true
rm -rf "$DIR/MultiMouse.app"
ditto "$TMP/out/MultiMouse.app" "$DIR/MultiMouse.app"

BIN="$HOME/.local/bin"; mkdir -p "$BIN"
if [ -L "$BIN/multimouse" ] || [ ! -e "$BIN/multimouse" ]; then
  ln -sf "$DIR/MultiMouse.app/Contents/Helpers/multimouse" "$BIN/multimouse"
fi
say "installed in $DIR"
# Next step for people; the Claude Code plugin does this part itself.
if [ -z "${MULTIMOUSE_PLUGIN:-}" ]; then
  case ":$PATH:" in *":$BIN:"*) say "now run: multimouse setup" ;; *) say "now run: $BIN/multimouse setup" ;; esac
fi
