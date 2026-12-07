#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR/package"
SRC_FILE="$SCRIPT_DIR/src/lyric-bridge.c"
OUT_BIN="$PKG_DIR/contents/ui/tools/lyricBridge"
PLASMOID_ID="com.local.spicylyrics"

if ! command -v kpackagetool6 >/dev/null 2>&1; then
    echo "Error: kpackagetool6 not found (KDE Plasma 6 is required)." >&2
    exit 1
fi

if ! command -v gcc >/dev/null 2>&1; then
    echo "Error: gcc not found (needed to build the native C WebSocket bridge)." >&2
    exit 1
fi

if ! command -v waybar-lyric >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/waybar-lyric" ]; then
    echo "Warning: waybar-lyric not found in PATH or ~/.local/bin/waybar-lyric." >&2
    echo "Install it from https://github.com/Nadim147c/waybar-lyric before using the widget." >&2
fi

mkdir -p "$(dirname "$OUT_BIN")"
gcc -O2 -Wall -Wextra -s "$SRC_FILE" -o "$OUT_BIN" -lcrypto

if kpackagetool6 -t Plasma/Applet --list 2>/dev/null | grep -qx "$PLASMOID_ID"; then
    kpackagetool6 -t Plasma/Applet -u "$PKG_DIR"
else
    kpackagetool6 -t Plasma/Applet -i "$PKG_DIR"
fi

chmod +x "$HOME/.local/share/plasma/plasmoids/$PLASMOID_ID/contents/ui/tools/lyricBridge"
echo "Installed $PLASMOID_ID. Right-click your Plasma panel -> Add or Manage Widgets -> Spicy Lyrics."
