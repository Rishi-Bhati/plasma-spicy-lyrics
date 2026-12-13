# Spicy Lyrics for KDE Plasma 6

A KDE Plasma 6 taskbar widget and concert-view popup for real-time word-by-word synced lyrics, styled after [Spicy Lyrics](https://github.com/Spikerko/spicy-lyrics) and powered by [waybar-lyric](https://github.com/Nadim147c/waybar-lyric).

## Features

- **Word-by-word karaoke sweep** at 60 FPS using `FrameAnimation` interpolation between MPRIS/lyric ticks.
- **Kinetic word lift & album-colored glow** on the currently singing word (`Kirigami.ImageColors` + `MultiEffect`).
- **Taskbar display (`CompactRepresentation`)**:
  - Fixed-width borderless lyrics directly on your KDE panel (no jumping layout or bulky pill).
  - Auto-panning single-line lyrics that keep the active word in view even on narrow panels, with selectable left / center / right text alignment (Settings → Taskbar text alignment; default center).
  - Breathing interlude dots during instrumental sections.
  - Click anywhere on the lyrics to open the compact popup; middle-click to toggle play/pause.
- **Concert view popup (`FullRepresentation`)**:
  - Compact blurred album-art glass backdrop (`340×410`).
  - Smooth auto-scrolling synced lyric sheet with clickable lines to seek directly (`waybar-lyric position --lyric`).
  - Interactive seek bar and transport controls (`Previous`, `Play/Pause`, `Next`).
- **Full-screen themes** (*Settings → Full-Screen (Cinema) Theme*; affect only the full-screen window):
  - **Classic** (default): blurred album-art backdrop, cover + transport, and the scrolling lyric sheet.
  - **Brat** (minimal): only the current word, centered on a flat lime-green background in small, slightly blurred black lowercase Calibri with punctuation stripped (parenthesised backing vocals in a smaller size) — no album art or metadata — with `Previous`/`Next` buttons near the bottom that only appear while you move the mouse (`Esc` still exits).
  - **Chalk**: hand-lettered words in pastel chalk on black, using 1–3 of seven pastels (coral, peach, butter, mint, sky, lavender, pink) matched to the album cover and taking turns line by line. Each word snaps into an exaggerated pose on its beat — tall, peeling, sprinting, bent into a smile — and words with a clear meaning act it out ("fall" drops, "love" beats, "whisper" shrinks). A small white doodle appears beside a word that names something ("moon", "queen", "coffee", "home"…), at most one per line. Lines appear word by word, as a stacked lockup, or along a curve. Scripts without chalk letters (Devanagari, Japanese, Arabic, …) use a normal font with the same chalk grain.
  - **Word**: the song is typed into a word processor from 2003 on an old CRT monitor with a slight fisheye bulge, scanlines and pixels big enough to see, filmed with a camera: bloom, lens falloff, soft corners, grain, a wandering shutter band and a slight handheld drift. The camera frames the line being typed and glides along with the cursor, to new lines and over page breaks. 4–8 times per song, a word that is held long enough is typed wrong first, gets a red squiggle, and is corrected with backspace. A built-in proofreader (English only, offline) underlines spelling mistakes and repeated words in red and grammar in green, with the rule shown below the line ("Double Negation", "Fragment", "Subject-Verb Agreement"…). Previous / play / next in the toolbar, the horizontal scroll bar (seek) and the window's close button work.
  - The theme can also be switched from inside the full-screen window: move the mouse and use the **Theme** picker in the top-right, next to Retry Sync and Exit (the choice is saved to settings).
- **Lyric timing tool** (stopwatch button in the popup, **Timing** button or `O` in full screen): shows the lyric lines and words scrolling past a white "now" playhead in real time, so you can see how far off they are. Fix it by dragging the lyrics, the mouse wheel (anywhere in full screen: up = earlier, down = later; `Shift` 10 ms, `Ctrl` 250 ms), `↑`/`↓`, the ±10/100/500 ms buttons, or **Tap** (`T`) the moment you hear a line begin (several taps are averaged). The fix is saved per song in `~/.local/share/plasma-spicy-lyrics/offsets.json` and restored whenever that song plays again, on top of the default offset in Settings.
- **Configurable**: Player priority (`-p`), profanity filter (`none` / `partial` / `full`), fixed taskbar width, font size, taskbar text alignment (left / center / right), full-screen theme, and auto-hide when idle.
- **Offline lyrics** (*Settings → Offline Lyrics*, on by default): every song's lyrics are saved to `~/.local/share/plasma-spicy-lyrics/lyrics` (configurable) as a readable `Artist - Title.lrc` plus exact word timing in `.sync/`. Saved lyrics are loaded first, with no network, for Spotify Direct and any MPRIS player (spotifast, VLC, MPV, browsers). You can also drop your own `Artist - Title.lrc` files in that folder. **Retry Sync** skips the saved copy, fetches online again and updates it.
- **Spotify Direct** (optional): reads playback from the Spotify Web API and prefetches lyrics for the next queued tracks. When the track plays on this machine (spotifast/spotify), the lyric clock and transport controls use the local MPRIS player, with the Web API as a fallback for remote devices.

## Requirements

- **KDE Plasma 6** (`plasmashell` 6.0+, `kpackagetool6`)
- **Qt 6** with `QtWebSockets` and `QtQuick.Effects` (`qt6-websockets`, `qt6-declarative`)
- **GCC + OpenSSL headers** (`gcc`, `openssl`) to compile the tiny (~27 KB, ~2 MB RSS) native C WebSocket bridge
- **[waybar-lyric](https://github.com/Nadim147c/waybar-lyric)** — either already installed in `$PATH` or `~/.local/bin/waybar-lyric` (any recent version; tested with `0.18.3`), or **bundled automatically**: if none is found, `install.sh` builds the pinned upstream commit (`a9c5b67`) with **Go ≥ 1.25** and ships it inside the widget. Force the bundled build even when a system copy exists with `SPICY_BUNDLE_WAYBAR_LYRIC=1 ./install.sh`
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

- `src/lyric-bridge.c` → `package/contents/ui/tools/lyricBridge`: Native C11 WebSocket bridge (~27 KB binary, ~2 MB RAM) that streams `waybar-lyric -q -d -T -u 100ms`, deduplicates `lines` per track, handles manual retries, and probes TCP connectivity for automatic recovery after network loss. It prefers a system `waybar-lyric` and falls back to the bundled copy next to the bridge.

### Third-party notice

The bundled `waybar-lyric` binary (built by `install.sh` at install time, not redistributed with this repository) is from [Nadim147c/waybar-lyric](https://github.com/Nadim147c/waybar-lyric), licensed under the **GNU AGPL-3.0**. Its source is available at the pinned upstream commit (`a9c5b67`). This widget merely executes it as a separate child process; no upstream code is linked or modified.
- `package/contents/ui/LyricBackend.qml`: Manages the local `WebSocketServer`, normalizes word/line timings, runs the 60 FPS interpolation clock, and dispatches player controls.
- `package/contents/ui/tools/spotifyDirect.py`: Optional Spotify Web API bridge (stdlib only): playback polling, multi-provider lyric search with cleaned titles and completeness checks, queue prefetch, and transport commands.
- `package/contents/ui/tools/lyricsStore.py`: Local lyric store (stdlib only), used as a module by `spotifyDirect.py` and as a CLI by the widget for MPRIS tracks.

## Tests

```bash
python3 -m unittest discover -s tests -v        # offline store tests
/usr/lib/qt6/bin/qmltestrunner -platform offscreen -input tests/tst_word.qml  # Word theme: grammar and typing
python3 tests/live_spotify_direct.py [--player]  # live fetch/prefetch checks (--player toggles play/pause and restores it)
```
- `package/contents/ui/SpicyWordLine.qml`: Renders left-to-right clipped sweep fills, kinetic lift, and lazy GPU glow on the active word.
- `package/contents/ui/CompactRepresentation.qml` & `FullRepresentation.qml`: Taskbar pill and concert view popup.
- `package/contents/ui/CinemaWindow.qml`: Full-screen shell (window, keyboard shortcuts, idle-control fade) that loads the selected theme; `ClassicCinemaTheme.qml`, `MinimalCinemaTheme.qml`, `ChalkCinemaTheme.qml` and `WordCinemaTheme.qml` are the interchangeable full-screen themes (listed in its `themes` property).
- `package/contents/ui/ChalkEngine.js`: Chalk theme alphabet (single-stroke letters), poses, word meanings, layouts, the pastel palette and the album-cover color picker. `ChalkDoodles.js` has the doodles and the words that trigger them. `shaders/chalk.frag` is its grain shader; after editing it, rebuild the compiled copy from `package/contents/ui/shaders`: `/usr/lib/qt6/bin/qsb --glsl "100 es,120,150,300 es" --hlsl 50 --msl 12 -o chalk.frag.qsb chalk.frag`.
- `package/contents/ui/WordEngine.js`: Word theme document layout, keystroke timing, typing mistakes and bitmap text. `WordGrammar.js` is its spelling and grammar checker (each rule is a short condition in `grammar()` or `sentence()`). `shaders/crt.frag` is the CRT and the camera, `shaders/glow.frag` the blur for its bloom; after editing one, rebuild its `.qsb` with the same `qsb` command as for `chalk.frag`.
- `scripts/make_word_assets.py`: Regenerates `WordFont.js` (rasterized from the Liberation fonts, SIL OFL 1.1), `WordList.js` (from the SCOWL en_US dictionary, notice in the file) and `word-icons.png`.
