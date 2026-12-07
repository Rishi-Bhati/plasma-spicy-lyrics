# Spicy Lyrics for KDE Plasma 6

A KDE Plasma 6 taskbar widget and concert-view popup for real-time word-by-word synced lyrics, styled after [Spicy Lyrics](https://github.com/Spikerko/spicy-lyrics) and powered by [waybar-lyric](https://github.com/Nadim147c/waybar-lyric).

## Features

- **Word-by-word karaoke sweep** at 60 FPS using `FrameAnimation` interpolation between MPRIS/lyric ticks.
- **Kinetic word lift & album-colored glow** on the currently singing word (`Kirigami.ImageColors` + `MultiEffect`).
- **Taskbar display (`CompactRepresentation`)**:
  - Fixed-width borderless lyrics directly on your KDE panel (no jumping layout or bulky pill).
  - Auto-panning single-line lyrics that keep the active word centered even on narrow panels.
  - Breathing interlude dots during instrumental sections.
  - Click anywhere on the lyrics to open the compact popup; middle-click to toggle play/pause.
- **Concert view popup (`FullRepresentation`)**:
  - Compact blurred album-art glass backdrop (`340×410`).
  - Smooth auto-scrolling synced lyric sheet with clickable lines to seek directly (`waybar-lyric position --lyric`).
  - Interactive seek bar and transport controls (`Previous`, `Play/Pause`, `Next`).
- **Configurable**: Player priority (`-p`), profanity filter (`none` / `partial` / `full`), fixed taskbar width, font size, and auto-hide when idle.

## Requirements

- **KDE Plasma 6** (`plasmashell` 6.0+, `kpackagetool6`)
- **Qt 6** with `QtWebSockets` and `QtQuick.Effects` (`qt6-websockets`, `qt6-declarative`)
- **GCC + OpenSSL headers** (`gcc`, `openssl`) to compile the tiny (~27 KB, ~2 MB RSS) native C WebSocket bridge
- **[waybar-lyric](https://github.com/Nadim147c/waybar-lyric)** installed in `$PATH` or `~/.local/bin/waybar-lyric`
- Any MPRIS-compatible music player (`spotify`, `spotifast`, `spotify_player`, browser MPRIS, etc.)

## Installation

```bash
git clone https://github.com/Rishi-Bhati/plasma-spicy-lyrics.git
cd plasma-spicy-lyrics
chmod +x install.sh
./install.sh
```

Then right-click your KDE Plasma panel → **Add or Manage Widgets...** → search for **Spicy Lyrics** and add it to your taskbar.

*(If the widget does not appear in the widget picker immediately, run `plasmashell --replace &`.)*

## Architecture

- `src/lyric-bridge.c` → `package/contents/ui/tools/lyricBridge`: Native C11 WebSocket bridge (~27 KB binary, ~2 MB RAM) that streams `waybar-lyric -q -d -T -u 100ms`, deduplicates `lines` per track, handles manual retries, and probes TCP connectivity for automatic recovery after network loss.
- `package/contents/ui/LyricBackend.qml`: Manages the local `WebSocketServer`, normalizes word/line timings, runs the 60 FPS interpolation clock, and dispatches player controls.
- `package/contents/ui/SpicyWordLine.qml`: Renders left-to-right clipped sweep fills, kinetic lift, and lazy GPU glow on the active word.
- `package/contents/ui/CompactRepresentation.qml` & `FullRepresentation.qml`: Taskbar pill and concert view popup.
