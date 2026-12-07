# Spicy Lyrics for KDE Plasma 6

A KDE Plasma 6 taskbar widget and concert-view popup for real-time word-by-word synced lyrics, styled after [Spicy Lyrics](https://github.com/Spikerko/spicy-lyrics) and powered by [waybar-lyric](https://github.com/Nadim147c/waybar-lyric).

## Features

- **Word-by-word karaoke sweep** at 60 FPS using `FrameAnimation` interpolation between MPRIS/lyric ticks.
- **Kinetic word lift & album-colored glow** on the currently singing word (`Kirigami.ImageColors` + `MultiEffect`).
- **Taskbar pill (`CompactRepresentation`)**:
  - Album-tinted translucent pill with subtle bottom track-progress indicator.
  - Auto-panning single-line lyrics that keep the active word centered even on narrow panels.
  - Breathing interlude dots during instrumental sections.
  - Click album art (or middle-click anywhere) to toggle play/pause; click lyric text to open the full popup.
- **Concert view popup (`FullRepresentation`)**:
  - Blurred album-art glass backdrop.
  - Smooth auto-scrolling synced lyric sheet with clickable lines to seek directly (`waybar-lyric position --lyric`).
  - Interactive seek bar and transport controls (`Previous`, `Play/Pause`, `Next`).
- **Configurable**: Player priority (`-p`), profanity filter (`none` / `partial` / `full`), max taskbar width, font size, album art/glow toggles, and auto-hide when idle.

## Requirements

- **KDE Plasma 6** (`plasmashell` 6.0+, `kpackagetool6`)
- **Qt 6** with `QtWebSockets` and `QtQuick.Effects` (`qt6-websockets`, `qt6-declarative`)
- **Python 3** with [`websockets`](https://pypi.org/project/websockets/) (`python-websockets` on Arch)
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

- `package/contents/ui/tools/lyricBridge`: Streams `waybar-lyric -q -d -T -u 100ms` over a local WebSocket and deduplicates the per-track `lines` payload so continuous ticks stay ~740 bytes.
- `package/contents/ui/LyricBackend.qml`: Manages the local `WebSocketServer`, normalizes word/line timings, runs the 60 FPS interpolation clock, and dispatches player controls.
- `package/contents/ui/SpicyWordLine.qml`: Renders left-to-right clipped sweep fills, kinetic lift, and lazy GPU glow on the active word.
- `package/contents/ui/CompactRepresentation.qml` & `FullRepresentation.qml`: Taskbar pill and concert view popup.
