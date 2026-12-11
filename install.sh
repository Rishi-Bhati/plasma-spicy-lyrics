#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR/package"
SRC_FILE="$SCRIPT_DIR/src/lyric-bridge.c"
OUT_BIN="$PKG_DIR/contents/ui/tools/lyricBridge"
WL_MODULE="github.com/Nadim147c/waybar-lyric"
WL_PIN="v0.18.4-0.20261202131949-a9c5b6761979"
WL_BIN="$PKG_DIR/contents/ui/tools/waybar-lyric"
PLASMOID_ID="com.local.spicylyrics"

if ! command -v kpackagetool6 >/dev/null 2>&1; then
    echo "Error: kpackagetool6 not found (KDE Plasma 6 is required)." >&2
    exit 1
fi

if ! command -v gcc >/dev/null 2>&1; then
    echo "Error: gcc not found (needed to build the native C WebSocket bridge)." >&2
    exit 1
fi

mkdir -p "$(dirname "$WL_BIN")"

if [ "${SPICY_BUNDLE_WAYBAR_LYRIC:-}" != "1" ] && { command -v waybar-lyric >/dev/null 2>&1 || [ -x "$HOME/.local/bin/waybar-lyric" ]; }; then
    echo "Using the waybar-lyric already on this system."
    rm -f "$WL_BIN"
elif command -v go >/dev/null 2>&1; then
    if env -u GOFLAGS GOBIN="$(dirname "$WL_BIN")" GOTOOLCHAIN=auto CGO_ENABLED=0 go install -trimpath -ldflags "-s -w -X main.Version=$WL_PIN" "$WL_MODULE@$WL_PIN"; then
        chmod +x "$WL_BIN" 2>/dev/null || true
        echo "Bundled waybar-lyric ($WL_PIN) into the plasmoid tools directory."
    else
        echo "Warning: failed to build waybar-lyric; MPRIS lyrics need waybar-lyric; see README." >&2
    fi
else
    echo "Warning: waybar-lyric not found and Go >= 1.25 is not installed; MPRIS lyrics need waybar-lyric; see README." >&2
fi

mkdir -p "$(dirname "$OUT_BIN")"
gcc -O2 -Wall -Wextra -s "$SRC_FILE" -o "$OUT_BIN" -lcrypto

if kpackagetool6 -t Plasma/Applet --list 2>/dev/null | grep -qx "$PLASMOID_ID"; then
    kpackagetool6 -t Plasma/Applet -u "$PKG_DIR"
else
    kpackagetool6 -t Plasma/Applet -i "$PKG_DIR"
fi

chmod +x "$HOME/.local/share/plasma/plasmoids/$PLASMOID_ID/contents/ui/tools/lyricBridge"
if [ -f "$HOME/.local/share/plasma/plasmoids/$PLASMOID_ID/contents/ui/tools/waybar-lyric" ]; then
    chmod +x "$HOME/.local/share/plasma/plasmoids/$PLASMOID_ID/contents/ui/tools/waybar-lyric" 2>/dev/null || true
fi
echo "Installed $PLASMOID_ID. Right-click your Plasma panel -> Add or Manage Widgets -> Spicy Lyrics."
