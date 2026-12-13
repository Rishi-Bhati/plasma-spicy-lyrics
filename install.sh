#!/usr/bin/env bash
# Builds the native helper and installs (or upgrades) the widget for the current user.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR/package"
TOOLS_DIR="$PKG_DIR/contents/ui/tools"
PLASMOID_ID="com.local.spicylyrics"

die() {
    echo "Error: $*" >&2
    exit 1
}

command -v kpackagetool6 >/dev/null || die "kpackagetool6 not found (KDE Plasma 6 is required)."
command -v python3 >/dev/null || die "python3 not found (it fetches the lyrics)."
command -v gcc >/dev/null || die "gcc not found (it builds the helper that talks to the music players)."
command -v pkg-config >/dev/null || die "pkg-config not found (pkgconf / pkg-config package)."

# sd-bus comes with systemd, elogind or basu
BUS_FLAGS=""
for candidate in "libsystemd:" "libelogind:-DUSE_ELOGIND" "basu:-DUSE_BASU"; do
    lib="${candidate%%:*}"
    if pkg-config --exists "$lib"; then
        BUS_FLAGS="${candidate#*:} $(pkg-config --cflags --libs "$lib")"
        break
    fi
done
[ -n "$BUS_FLAGS" ] || die "the sd-bus headers are missing (libsystemd-dev / systemd-devel / systemd-libs, or elogind / basu)."

# shellcheck disable=SC2086 # BUS_FLAGS is a list
gcc -O2 -Wall -Wextra -s "$SCRIPT_DIR/src/lyric-bridge.c" -o "$TOOLS_DIR/lyricBridge" $BUS_FLAGS
chmod +x "$TOOLS_DIR/lyricBridge"
rm -f "$TOOLS_DIR/waybar-lyric" # bundled by older versions
rm -rf "$TOOLS_DIR/__pycache__"

if kpackagetool6 -t Plasma/Applet --list 2>/dev/null | grep -qx "$PLASMOID_ID"; then
    kpackagetool6 -t Plasma/Applet -u "$PKG_DIR"
else
    kpackagetool6 -t Plasma/Applet -i "$PKG_DIR"
fi
chmod +x "${XDG_DATA_HOME:-$HOME/.local/share}/plasma/plasmoids/$PLASMOID_ID/contents/ui/tools/lyricBridge"

echo "Installed $PLASMOID_ID. Right-click your Plasma panel -> Add or Manage Widgets -> Spicy Lyrics."
echo "Upgraded a widget that is already in the panel? Restart Plasma to load it:"
echo "    systemctl --user restart plasma-plasmashell.service"
