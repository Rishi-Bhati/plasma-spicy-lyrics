# More Feature Ideas & Product Roadmap for `ilovelyrics` (`plasma-spicy-lyrics`)

*Research & roadmap sweep — read-only exploration (no other files modified). Grounded in the current Plasma 6 / QML / GLSL / C MPRIS bridge / PipeWire + 4/6-stem HT-Demucs codebase (`HEAD` at `f6e932c`).*

> **Methodology note:** Web research was skipped in this pass due to browser/web-search tooling failure in the environment. All findings, file references, and technical assessments are grounded directly in codebase inspection (`package/`, `src/`, `tests/`, `install.sh`, `git log`) and domain knowledge.

---

## Scope & Relationship to Prior Reports

This report catalogs practical features, audio/UX leftovers, KDE desktop integrations, packaging/distribution milestones, performance/battery wins, and contributor/testing gaps **beyond** what already ships today (4 Cinema themes, 4-stem and 6-stem HT-Demucs karaoke + live stem deck with Guitar/Piano presets, timing fixer, multi-source lyric voting, Spotify Direct, fullscreen cursor auto-hide, and `systemd-inhibit` screen-sleep lock).

Prior reports already explored novelty/party concepts ([`docs/party-trick-ideas.md`](party-trick-ideas.md)) and headline demo capabilities ([`docs/showcase-feature-ideas.md`](showcase-feature-ideas.md)). Those are **not repeated here**, except where a specific unresolved item now rises in priority as a high-leverage product win — each candidate below is explicitly tagged **`[New]`** or **`[From prior report]`**.

---

## Quick Wins (S: ~0.5–2 days)

### 1. In-Settings Karaoke Diagnostic & One-Click Environment Check `[New]`
- **Pitch:** Add a **"Test Karaoke Setup"** button and live status readout directly inside Settings → Karaoke (`configGeneral.qml`) that invokes `karaoke.py --check` (`package/contents/ui/tools/karaoke.py:903`) with the configured Python path and displays detected GPU, CUDA/ROCm availability, installed `torch`/`demucs` versions, and whether 4-stem/6-stem real-time separation will work.
- **User value:** Today users type a raw virtualenv path into `karaokePythonField` (`configGeneral.qml:335`) with no browse button and no validation — typos or missing CUDA wheels only surface after pressing `K` in Cinema Mode and watching it silently fall back to `center`. Immediate inline feedback eliminates the #1 karaoke onboarding paper cut.
- **Effort / files:** **S (~0.5 day)** — `package/contents/ui/configGeneral.qml` (wire a `RunCommand` call to `karaoke.py --check` + display JSON result + file-picker button for Python binary), `package/contents/ui/tools/karaoke.py` (already implements `--check`).
- **Risk:** Very low. `karaoke.py --check` is already implemented and fast; just ensure a short timeout and non-blocking execution so the Settings dialog never freezes.

### 2. GitHub Actions CI Pipeline (Unit Tests, QML Tests, C Build, Shellcheck) `[New]`
- **Pitch:** Add `.github/workflows/ci.yml` (no `.github/` directory exists today) to automatically run `gcc -O2 -Wall -Wextra` on `src/lyric-bridge.c`, `python3 -m unittest discover -s tests`, `qmltestrunner -platform offscreen` on `tests/tst_*.qml`, and `shellcheck install.sh` on every push and PR.
- **User value:** Prevents regressions in lyric parsing, timing math, karaoke mixing, and C bridge compilation; gives contributors instant confidence before merging PRs.
- **Effort / files:** **S (~0.5–1 day)** — new `.github/workflows/ci.yml` (Arch or Ubuntu container with `qt6-declarative`, `qt6-websockets`, `libsystemd-dev`, `python3`, `shellcheck`).
- **Risk:** Low. Main nuance is ensuring `qmltestrunner` finds Qt 6 / Plasma QML import paths cleanly in headless CI (`QT_QPA_PLATFORM=offscreen`).

### 3. Dynamic PipeWire Stream Matching for Karaoke (Non-Spotify Players) `[New]`
- **Pitch:** Replace the hardcoded `"spotify"` default stream filter (`karaoke.py:899`, never overridden by `LyricBackend.qml:1124`) with automatic matching against the currently active MPRIS player's PipeWire application/binary name (e.g., `firefox`, `chromium`, `mpv`, `vlc`, `elisa`, `strawberry`), plus an optional manual stream override in Settings.
- **User value:** Unlocks live Karaoke and the 4/6-stem deck for YouTube Music in browsers, local FLAC/MP3 players (`mpv`/`vlc`/`strawberry`), and Tidal/Cider — not just Spotify/Spotifast.
- **Effort / files:** **S (~1 day)** — `package/contents/ui/LyricBackend.qml` (pass active MPRIS player identity / derived `--match` token to `karaoke.py`), `package/contents/ui/tools/karaoke.py` (`Router` stream matching + multi-token fallback), `package/contents/ui/configGeneral.qml` + `main.xml` (optional custom match override).
- **Risk:** Low–Medium. Browsers expose generic PipeWire stream names (`Firefox`, `Chromium`) that can capture notification sounds or other tabs alongside music; mitigate by documenting the browser-tab caveat and showing the matched sink-input name in the karaoke status tooltip.

### 4. In-Cinema Shortcut Cheat-Sheet (`?`) & Actionable Error Toasts `[New]`
- **Pitch:** Add a translucent keyboard-shortcut cheat-sheet overlay triggered by `?` (or a small `?` icon in the top-right Cinema bar) and upgrade tooltip-only failure states (`karaokeTip` in `FullRepresentation.qml:334`, Spotify token expiry, bridge crash, GPU slow fallback) into brief, actionable in-window toasts (e.g., *"GPU too slow for 6-stem — fell back to center"* or *"Spotify session expired — Open Settings"*).
- **User value:** `CinemaWindow.qml` now has 15+ hotkeys (`K`, `O`, `T`, `P`, `N`, `1`–`6`, `0`, `+`/`-`/`0`, `Esc`, `Backspace`, arrows, wheel). Almost nobody remembers them all without checking `README.md`, and error states currently hide behind hover tooltips.
- **Effort / files:** **S (~1 day)** — `package/contents/ui/CinemaWindow.qml`, `package/contents/ui/FullRepresentation.qml`.
- **Risk:** Very low. Pure QML UI; ensure toasts auto-dismiss and never block playback controls.

### 5. Scripted Karaoke Venv Setup (`scripts/setup-karaoke.sh`) `[New]`
- **Pitch:** Ship a guided shell script that detects NVIDIA CUDA / AMD ROCm / CPU, creates `~/.local/share/plasma-spicy-lyrics/karaoke-venv`, installs the right PyTorch wheel + `demucs`, verifies with `karaoke.py --check`, and prints (or optionally applies via `kwriteconfig6`) the exact `karaokePython` path.
- **User value:** Installing `torch` + `demucs` with the right CUDA index URL is currently the single hardest manual step for new users. One command turns a 20-minute troubleshooting chore into a 2-minute guided install.
- **Effort / files:** **S (~1 day)** — new `scripts/setup-karaoke.sh`, small README update.
- **Risk:** Low–Medium. GPU/driver combinations vary across Arch/Fedora/Ubuntu (CUDA 12.x vs ROCm vs Python 3.13/3.14 wheel availability); script should check Python version (prefer 3.11/3.12 if available) and fail clearly with exact manual fallback commands.

### 6. Browser / YouTube / SoundCloud Artist-Title Split Heuristics in `lyricsFetch.py` `[New]`
- **Pitch:** Extend `lyricsStore.py:53` (`clean_title`, which already strips parenthetical/dash noise) and `lyricsFetch.py` (`Song` normalization, which already extracts YouTube IDs for `p_simpmusic` at line 753) to detect noisy browser MPRIS metadata where `artist` is an uploader/channel (`"VEVO"`, `"- Topic"`, `"Official"`, `"Records"`) and `title` contains `"Artist - Track"`. Split and cross-query the real artist + title before voting across providers.
- **User value:** Dramatically improves lyric hit-rate when playing songs in Firefox/Chromium (YouTube, SoundCloud, Bandcamp) instead of Spotify, where MPRIS routinely sends the channel name as `xesam:artist`.
- **Effort / files:** **S (~1 day)** — `package/contents/ui/tools/lyricsFetch.py`, `package/contents/ui/tools/lyricsStore.py`, `tests/test_lyrics_fetch.py` (add regression tests for YouTube/VEVO/Topic/SoundCloud titles).
- **Risk:** Low. Must guard against over-splitting legitimate hyphenated song titles when `artist` is already a real artist (only apply channel-name heuristics when `artist` matches uploader patterns or `title` begins with `<artist> - `).

### 7. Accessibility Baseline: Reduced Motion, Global Font Scaling & Screen-Reader Labels `[New]`
- **Pitch:** Respect KDE's system animation speed / reduced-motion preference (disabling CRT camera shake, Chalk bounce, and panel lift when animations are disabled or reduced), extend `cinemaFontScale` (`+`/`-`/`0`, currently wired only to `ClassicCinemaTheme.qml` at `CinemaWindow.qml:1000`) to Brat/Chalk/Word, and add `Accessible.name` / `Accessible.role` annotations (currently zero occurrences across `package/contents/ui/*.qml`) to interactive controls in `FullRepresentation.qml`, `CinemaWindow.qml`, and `SyncPanel.qml`.
- **User value:** Makes the widget genuinely usable for motion-sensitive users (CRT wobble + stem shake can trigger vestibular discomfort), low-vision users, and Orca screen-reader users on Plasma 6.
- **Effort / files:** **S (~1–2 days)** — `package/contents/ui/CinemaWindow.qml`, `ClassicCinemaTheme.qml`, `MinimalCinemaTheme.qml`, `ChalkCinemaTheme.qml`, `WordCinemaTheme.qml`, `FullRepresentation.qml`, `CompactRepresentation.qml`, `SyncPanel.qml`, `configGeneral.qml`.
- **Risk:** Very low. `Chalk` and `Word` have custom canvas/bitmap layouts, so scaling them cleanly needs bounded clamps (e.g., `0.75x–1.5x`) to avoid clipping.

### 8. Local `.lrc` Quick-Edit & Direct Audio-Tag Reader (`SYLT`/`USLT`/Vorbis `LYRICS`) `[New]`
- **Pitch:** Add an **"Edit Lyrics"** button in the popup / timing panel that opens the active song's cached `.lrc` in the user's default editor (`xdg-open`) and auto-reloads on save; and extend `local_file_lyrics()` (`lyricsFetch.py:963`, which already reads sidecar `.lrc` files and MPRIS `xesam:asText`) to also read embedded binary tags (`SYLT`/`USLT` in MP3/ID3v2, `LYRICS` in FLAC/Vorbis/Opus/MP4) directly from `file://` URLs when players like `mpv` or `vlc` do not expose `xesam:asText` over MPRIS.
- **User value:** Local-library listeners get instant lyrics for bootlegs, demos, and self-tagged FLAC/MP3 files with zero network calls, and fixing a single mistyped word takes one click instead of navigating to `~/.local/share/plasma-spicy-lyrics/lyrics/`.
- **Effort / files:** **S (~1–2 days)** — `package/contents/ui/tools/lyricsFetch.py` (`local_file_lyrics()`, optional `mutagen` or minimal stdlib FLAC/ID3 reader), `package/contents/ui/tools/lyricsStore.py`, `package/contents/ui/FullRepresentation.qml`, `tests/test_lyrics_fetch.py`.
- **Risk:** Low. Keep `mutagen` strictly optional so zero new hard dependencies are introduced.

### 9. Battery & Power-Profile-Aware Animation Throttling + Idle GPU VRAM Release `[New]`
- **Pitch:** Watch UPower / `power-profiles-daemon` over D-Bus (or `/sys/class/power_supply`) to optionally cap `maxFps` to 30 fps and tone down heavy shaders when on battery or Power Saver; and auto-unload the `htdemucs` PyTorch model (releasing ~1–2 GB GPU VRAM and letting GPU clocks idle) if playback stays paused for >5 minutes while Karaoke is enabled, re-warming seamlessly on resume.
- **User value:** Laptop users won't burn battery running 60 fps shaders unplugged or accidentally leave a 1.5 GB CUDA context pinned in VRAM overnight after pausing a song.
- **Effort / files:** **S (~1–2 days)** — `package/contents/ui/tools/karaoke.py` (pause-idle timer + `torch.cuda.empty_cache()`), `package/contents/ui/LyricBackend.qml`, `configGeneral.qml`, `main.xml` (battery-saver toggle + idle timeout).
- **Risk:** Low–Medium. Re-warming `htdemucs` on resume adds ~1–2 s before karaoke kicks back in; make the idle-unload timeout configurable (default 5–10 min) and show a brief status indicator while re-warming.

### 10. Shader Build Script & Expanded Automated Test Suite `[New]`
- **Pitch:** Add `scripts/build-shaders.sh` (with a `--check` mode for CI to verify compiled `.frag.qsb` binaries stay in sync with `.frag` sources), add `CONTRIBUTING.md` with a theme-authoring checklist, and expand `tests/` (currently only `tst_backend.qml`, `tst_cinema_inhibit.qml`, `tst_wordline.qml`, `tst_word.qml`) with QML tests for `ClassicCinemaTheme`, `ChalkCinemaTheme`, `MinimalCinemaTheme`, `SyncPanel`, and `CinemaWindow`'s stem deck preset matching.
- **User value:** Prevents `.frag` / `.qsb` drift, lowers the barrier for community-contributed Cinema themes, and catches UI regressions automatically.
- **Effort / files:** **S (~1–2 days)** — `scripts/build-shaders.sh`, `CONTRIBUTING.md`, `tests/tst_classic.qml`, `tests/tst_sync_panel.qml`, `tests/tst_stem_deck.qml`.
- **Risk:** Very low. Pure developer infrastructure.

---

## Medium (M: ~2–4 days)

### 11. Writer-Stage Stem Gain Mixing (70 ms Latency) + 25 ms Sub-Block Envelopes Across All Themes `[From prior report: showcase-feature-ideas.md]`
- **Pitch:** Close the two remaining audio/visual pipeline gaps left over from the initial Live Stem Cinema shipment (`5585814`, `a5b8397`):
  1. **Writer-stage gain mixing:** `mix_with_gains()` (`karaoke.py:500`) still runs inside `DemucsEngine.process()` *before* `TransitionMixer.wet_fifo`, so mute/solo/preset clicks lag ~810 ms (4-stem) or ~1.3 s (6-stem) and step abruptly on block boundaries. Buffering `part` + separated stems through `TransitionMixer` and mixing inside `Pipeline.writer()` with a ~15 ms linear ramp cuts response to **~70 ms**.
  2. **25 ms sub-block envelopes across all themes:** `karaoke.py:499` still computes one scalar RMS per 250 ms (4-stem) or 500 ms (6-stem) pass, polled at 10 Hz (`karaoke.py:982`) and delayed client-side via `_stemEnergyQueue` (`LyricBackend.qml:1189`). Computing ~25 ms (~40 Hz) sub-block envelopes emitted directly from `Pipeline.writer()` eliminates transient smearing and clock drift — then extend stem reactivity beyond `ClassicCinemaTheme.qml` (which currently only uses `bass` and `vocals` at lines 50–55) to `drums` + `guitar`/`piano` and into **Word** (CRT drum jolt + bass haze), **Chalk** (drum chalk-dust burst), and **Brat** (snare micro-snap).
- **User value:** Makes the live 4/6-stem deck feel like real hardware instead of lagging ~1 second behind clicks, and turns drum hits from smeared blobs into razor-sharp, audio-locked visual physics across every Cinema theme.
- **Effort / files:** **M (~2–3 days)** — `package/contents/ui/tools/karaoke.py` (`TransitionMixer`, `DemucsEngine.process()`, `Pipeline.writer()`), `package/contents/ui/LyricBackend.qml`, `ClassicCinemaTheme.qml`, `WordCinemaTheme.qml`, `ChalkCinemaTheme.qml`, `MinimalCinemaTheme.qml`, `shaders/{crt,chalk}.frag` (+ `.qsb` rebuild), `tests/test_karaoke.py`.
- **Risk:** Medium. Buffering 6 stems in `TransitionMixer` uses ~3–4 MB RAM (negligible), but careful queue handoff is required so `Pipeline.writer()` never underruns `pacat`.

### 12. CPU-Only 3-Band EQ Isolator Deck Fallback (`CenterEngine`) `[From prior report: party-trick-ideas.md / showcase-feature-ideas.md]`
- **Pitch:** Upgrade `CenterEngine` (`karaoke.py:422`, currently a fixed mid-side vocal canceller with no deck controls) into a zero-latency pure-numpy 3-band Linkwitz-Riley / biquad **Isolator EQ (Low / Mid / High)** + **Center Vocal Cancel** + 3-band FFT energy telemetry, exposing a 4-slider deck in Cinema Mode even on laptops without NVIDIA GPUs.
- **User value:** Right now `stemsAvailable` (`LyricBackend.qml:75`) is `false` for every AMD/Intel/CPU-only user, hiding the entire Stem Deck UI. A CPU-friendly EQ + Center Cancel deck makes the Cinema mixer and audio-reactive themes genuinely useful for 100% of KDE users.
- **Effort / files:** **M (~2 days)** — `package/contents/ui/tools/karaoke.py` (`CenterEngine` biquad filter bank + stateful `zi` across 1024-frame blocks + FFT band energy), `package/contents/ui/LyricBackend.qml` (expose `eq` deck mode), `package/contents/ui/CinemaWindow.qml`, `tests/test_karaoke.py`.
- **Risk:** Low–Medium. Pure numpy biquad filtering on 1024-frame float32 blocks takes <0.5 ms CPU, but filter state continuity (`zi`) across blocks must be exact to avoid clicks.

### 13. Native TTML Translations & Romanization (`x-translation` / `x-roman`) `[From prior report: showcase-feature-ideas.md #6]`
- **Pitch:** Stop discarding `x-translation` and `x-roman` spans in `parse_ttml()` (`package/contents/ui/tools/lyricsFetch.py:169`), persist them alongside `.lrc` files (extended tags or sidecar), and add a toggleable **`L`** hotkey in Cinema Mode + popup showing phonetic romanization and/or translation beneath each line in Classic (and as Word 2003 review-margin comments in Word theme, where `WordFont.js` is Latin-only).
- **User value:** Massive daily utility for anyone listening to K-pop, J-pop, anime OSTs, Latin, Hindi/Punjabi, or European music — and for TTML tracks that already carry these spans, it requires **zero external API keys and zero new dependencies**.
- **Effort / files:** **M (~2–3 days)** — `package/contents/ui/tools/lyricsFetch.py` (`parse_ttml()`), `package/contents/ui/tools/lyricsStore.py` (serialize/deserialize translation & romanization tracks), `package/contents/ui/LyricBackend.qml`, `ClassicCinemaTheme.qml`, `WordCinemaTheme.qml`, `FullRepresentation.qml`, `tests/test_lyrics_fetch.py`, `tests/test_lyrics_store.py`.
- **Risk:** Low–Medium. Not every TTML file includes `x-translation`/`x-roman`; UI should show the `L` toggle only when the current track has secondary tracks (with an optional phase-2 plugin/script hook for on-demand offline transliteration).

### 14. Packaging & Distribution: AUR `PKGBUILD`, KDE Store `.plasmoid` Bundle & Release Automation `[New]`
- **Pitch:** Publish an official `packaging/aur/PKGBUILD` (Arch/EndeavourOS), automate `.plasmoid` archive generation + GitHub Releases via GitHub Actions, and plan a clean reverse-DNS plugin ID migration (from `com.local.spicylyrics` in `package/metadata.json:11` to e.g. `io.github.rishibhati.spicylyrics`) with KDE Store / Pling submission notes.
- **User value:** Right now users must `git clone`, manually install `gcc`/`pkg-config`/`systemd-libs`, and run `./install.sh`. An AUR package (`yay -S plasma6-applets-spicy-lyrics-git`) and KDE Store listing make installation and upgrades effortless for the wider KDE community.
- **Effort / files:** **M (~2–3 days)** — new `packaging/aur/PKGBUILD`, `.github/workflows/release.yml`, `package/metadata.json` (careful ID migration), `README.md`.
- **Risk:** Medium. Changing `Id` in `package/metadata.json` breaks in-place upgrades for existing panel instances (users must re-add the widget once), and KDE Store `.plasmoid` bundles cannot ship a single precompiled `lyricBridge` binary for all architectures/libcs without a pure-Python fallback (#23) or distro packaging.

### 15. KDE Global Shortcuts & D-Bus Control Surface `[New]`
- **Pitch:** Expose widget actions via a lightweight D-Bus interface (e.g., `org.spicylyrics.Control` on `src/lyric-bridge.c` or Plasma `Plasmoid.contextualActions`) + KDE global shortcut bindings so users can press system-wide hotkeys from any window to **Toggle Cinema Mode**, **Toggle Karaoke**, **Cycle Cinema Theme**, **Nudge Lyrics ±50 ms**, or **Retry Lyrics Source**.
- **User value:** Power users on Plasma 6 expect global hotkeys. Toggling fullscreen Cinema Mode or Karaoke with `Meta+Shift+L` / `Meta+Shift+K` while coding or gaming makes the widget feel like a first-class KDE component.
- **Effort / files:** **M (~2 days)** — `src/lyric-bridge.c` (expose `org.spicylyrics.Control` D-Bus methods forwarding over the existing WS bus), `package/contents/ui/LyricBackend.qml` + `main.qml` (handle control commands + `Plasmoid.contextualActions`).
- **Risk:** Medium. Plasma 6 QML plasmoids only get one built-in global shortcut (`Activate Widget`) out of the box; a D-Bus interface in `lyricBridge` makes every action scriptable and trivially bindable in KDE System Settings → Shortcuts.

### 16. Multi-Screen "Stage & Booth" Mode `[From prior report: showcase-feature-ideas.md #5]`
- **Pitch:** Add a display picker (`Qt.application.screens`) in `FullRepresentation.qml` and `CinemaWindow.qml` so users can launch fullscreen Cinema Mode onto a second monitor or living-room HDMI TV (`win.screen = targetScreen` before `showFullScreen()`), while keeping the popup or a compact floating **Booth** controller (theme switch, stem deck, timing fixer, retry lyrics, next/prev) on their primary screen.
- **User value:** Immediately practical for dual-monitor desks (dedicated lyrics monitor) and living-room TVs without exposing settings/cursor clutter on the display everyone is watching.
- **Effort / files:** **M (~2–3 days)** — `package/contents/ui/main.qml`, `package/contents/ui/CinemaWindow.qml`, `package/contents/ui/FullRepresentation.qml`, `package/contents/config/main.xml` (remember preferred screen name).
- **Risk:** Medium. KWin 6 Wayland honors `Window.screen` before `showFullScreen()`, but moving an already-open fullscreen window across monitors requires recreating the `Loader` item on the new screen; needs real multi-monitor KWin Wayland verification.

### 17. Queue-Prefetched "Up Next" Preview & Smooth Theme Transitions `[From prior report: showcase-feature-ideas.md #4]`
- **Pitch:** Surface the next track metadata that `spotifyDirect.py:295` *already fetches* from `/v1/me/player/queue` into `LyricBackend.qml` (`nextTitle`, `nextArtist`, `nextCover`), preload the next album cover texture, and render a subtle **"Up Next"** pill + smooth cross-dissolve / page-break / chalk-erase transition during the final 4–5 seconds of a song.
- **User value:** Eliminates the jarring flash/blank gap between tracks in Cinema Mode and gives listeners an at-a-glance preview of what's queued next.
- **Effort / files:** **M (~2–3 days)** — `package/contents/ui/tools/spotifyDirect.py`, `package/contents/ui/LyricBackend.qml`, `ClassicCinemaTheme.qml`, `WordCinemaTheme.qml`, `ChalkCinemaTheme.qml`.
- **Risk:** Low. Queue prefetch only works with Spotify Direct; MPRIS-only players gracefully get a clean 350 ms cross-dissolve on track change without the pre-end badge.

### 18. Opt-In Scrobbling (ListenBrainz / Last.fm) & Discord Lyric Rich Presence `[New]`
- **Pitch:** Add two lightweight, opt-in stdlib Python helpers connected to the existing local WebSocket bus (`wsClient.py`): (1) a **ListenBrainz / Last.fm scrobbler** that submits plays after 50% or 4 minutes (works for *any* MPRIS player, including Spotifast/mpv/VLC), and (2) **Discord Rich Presence** via the local Unix IPC socket (`/run/user/$UID/discord-ipc-0`) showing the current track *and* optionally the live active lyric snippet.
- **User value:** Consolidates two of the most popular companion tools Linux music listeners otherwise install separately, leveraging `lyric-bridge.c`'s accurate playback clock and `LyricBackend.qml`'s active line.
- **Effort / files:** **M (~2–3 days)** — new `package/contents/ui/tools/scrobbler.py` and/or `discordPresence.py`, `package/contents/ui/LyricBackend.qml`, `package/contents/ui/configGeneral.qml`, `package/contents/config/main.xml`.
- **Risk:** Medium. Discord rate-limits Rich Presence updates (~1 update per 15 s), so live-lyric RPC must be throttled rather than updated every line; Last.fm requires MD5 API signing + session auth, whereas ListenBrainz needs only a single user token (ship ListenBrainz first).

### 19. Opt-In KDE Desktop Notifications & Local Listening Stats Ledger `[New + From prior report: party-trick-ideas.md #10]`
- **Pitch:** Add (a) opt-in KDE desktop notifications (`org.freedesktop.Notifications` via `qdbus6`/`notify-send` or `lyricBridge`) on track change / karaoke ready / fallback when the widget is hidden or Cinema Mode is closed, and (b) a 100% local `history.jsonl` play ledger in `~/.local/share/plasma-spicy-lyrics/` powering a compact **"Stats"** drawer in the popup (top artists, total karaoke minutes, most-played tracks, most-common words from saved `.lrc` files).
- **User value:** Useful daily polish for users who enable `hideWhenIdle` or keep the panel collapsed, plus a zero-cloud personal listening log.
- **Effort / files:** **M (~2 days)** — `package/contents/ui/tools/lyricsStore.py`, `package/contents/ui/LyricBackend.qml`, `package/contents/ui/FullRepresentation.qml`, `configGeneral.qml`, `main.xml`.
- **Risk:** Low. Keep both strictly opt-in with a clear "Clear listening history" button.

---

## Big Swings (L: ~4–8 days)

### 20. Lookahead Vocal Melody Ribbon ("See the Voice Before You Hear It") `[From prior report: showcase-feature-ideas.md #3]`
- **Pitch:** Run a vectorized numpy YIN pitch tracker (~35 lines, <2 ms CPU) on the separated `vocals` stem inside `DemucsEngine.process()` — which sits ~810 ms *ahead* of speaker output — and render a luminous Catmull-Rom vocal-melody silk ribbon in `ClassicCinemaTheme.qml` showing upcoming notes, vibrato, and falsetto leaps sweeping in before you hear them.
- **User value:** Turns GPU karaoke latency from a limitation into a one-of-a-kind synesthetic visual that helps singers anticipate pitch changes and looks unlike any other desktop music app.
- **Effort / files:** **L (~4–5 days)** — `package/contents/ui/tools/karaoke.py` (numpy YIN + confidence gating + timestamped pitch stream), `package/contents/ui/LyricBackend.qml` (pitch ring buffer), new `package/contents/ui/VocalRibbon.qml`, `ClassicCinemaTheme.qml`, `tests/test_karaoke.py`.
- **Risk:** Medium–High. GPU-only (needs clean separated vocals); rap/spoken passages and heavy vocal harmonies need strict confidence gating so the ribbon dissolves gracefully instead of jittering.

### 21. One-Tap 15-Second Wayland Showcase Clip Exporter `[From prior report: showcase-feature-ideas.md #7]`
- **Pitch:** Press `Shift+R` in Cinema Mode to capture a 15-second 720p/1080p clip (16:9 or 9:16 vertical) directly from a downscaled Qt `ShaderEffectSource` + PipeWire `parec` monitor audio, muxed with `ffmpeg` into `~/Videos/SpicyLyrics/` and copied to the clipboard via `wl-copy` — bypassing Wayland `xdg-desktop-portal` permission prompts entirely.
- **User value:** Lets users share Word typos, Chalk animations, or stem-solo moments straight to Discord/Telegram/Reels in one keystroke — turning everyday users into organic showcases for `ilovelyrics`.
- **Effort / files:** **L (~4–5 days)** — new `package/contents/ui/tools/clipRecord.py`, `package/contents/ui/CinemaWindow.qml` (`ShaderEffectSource` readback + REC pill + aspect toggle), `tests/`.
- **Risk:** High. Frame-grabbing at 30 fps on 4K displays can stall the QML render thread unless downscaled via an offscreen `ShaderEffectSource`, and A/V sync between Qt frame timestamps and `parec` audio start must be rock-solid.

### 22. KRunner Integration & Lyric-Library Full-Text Search `[New]`
- **Pitch:** Ship an optional KDE Plasma 6 D-Bus KRunner plugin (`plasma-spicy-lyrics-runner`) — plus an in-popup search bar — that indexes `~/.local/share/plasma-spicy-lyrics/lyrics/*.lrc` so pressing `Alt+Space` and typing a remembered lyric fragment (*"can't find nobody"*) immediately surfaces matching songs from your offline library, lets you copy the stanza, or launches/plays the track.
- **User value:** Every song you play is already saved as a local `.lrc` file, turning `~/.local/share/plasma-spicy-lyrics/lyrics/` into a personal lyric archive. Making it searchable from KRunner is peak KDE Plasma ecosystem integration.
- **Effort / files:** **L (~4–5 days)** — new `runner/` D-Bus Python service + `.desktop` service file under `~/.local/share/krunner/dbusplugins/`, `install.sh` optional install hook, `package/contents/ui/tools/lyricsStore.py` (fast inverted index / cache), `FullRepresentation.qml` (optional in-popup search).
- **Risk:** Medium. Requires installing an extra KRunner D-Bus plugin & systemd user service outside the `.plasmoid` sandbox, so it belongs in `install.sh` / AUR rather than a pure KDE Store `.plasmoid`.

### 23. Pure-Python D-Bus Fallback for `lyricBridge` (Zero-Compile KDE Store Compatibility) `[New]`
- **Pitch:** Provide a lightweight pure-Python MPRIS bridge fallback (`tools/lyricBridge.py` using `dbus-next` or `gdbus`/raw Unix-socket D-Bus) that `LyricBackend.qml` falls back to if the compiled C `lyricBridge` binary is missing or incompatible with the user's architecture/glibc.
- **User value:** Unblocks true one-click installation from **KDE Store / Discover / Get New Widgets** without requiring `gcc`, `pkg-config`, and `systemd-devel` headers on the user's machine.
- **Effort / files:** **L (~4–6 days)** — new `package/contents/ui/tools/lyricBridge.py`, `package/contents/ui/LyricBackend.qml` (binary probe + fallback launch), `tests/test_bridge.py` (run bridge test suite against both C and Python implementations).
- **Risk:** Medium–High. Maintaining protocol parity with `src/lyric-bridge.c` (especially sub-10 ms seek/position smoothing and player priority) adds ongoing maintenance cost; must share the exact same `tests/test_bridge.py` contract test suite.

---

## Top 5 to Do Next

1. **Writer-Stage Stem Gain Mixing + 25 ms Sub-Block Envelopes Across All Themes (#11)** *(From prior report)*
   - **Why now:** Live 4/6-stem karaoke and the stem deck just shipped (`5585814`, `a5b8397`, `9b4a0a0`), and these two pipeline upgrades are the single highest-impact quality jump on top of that work — cutting mute/solo latency from ~810 ms / ~1.3 s to ~70 ms and extending sharp, audio-locked stem reactivity from Classic to Word, Chalk, and Brat.
2. **Native TTML Translations & Romanization (#13)** *(From prior report)*
   - **Why now:** `lyricsFetch.py:169` already receives and discards `x-translation` and `x-roman` spans from TTML sources. Preserving and rendering them (especially in Classic and as Word 2003 margin comments) delivers huge everyday value for non-English music with zero external API keys or dependencies.
3. **In-Settings Karaoke Diagnostic (`--check`) + Scripted Venv Setup (#1 + #5)** *(New)*
   - **Why now:** With 4-stem and 6-stem HT-Demucs now front-and-center, setting up a CUDA `torch` + `demucs` Python venv is the steepest friction point for every new user. Pairing an inline `--check` test button in `configGeneral.qml` with `scripts/setup-karaoke.sh` turns karaoke from an expert-only feature into a 2-minute guided flow.
4. **Dynamic PipeWire Stream Matching for Non-Spotify Players (#3)** *(New)*
   - **Why now:** `ilovelyrics` prides itself on working with "any MPRIS player", yet Karaoke/Stem Deck currently defaults to `--match spotify` (`karaoke.py:899`, `LyricBackend.qml:1124`). Matching the active MPRIS player's PipeWire stream unlocks Karaoke and Stems for YouTube Music (Firefox/Chromium), `mpv`, `VLC`, and local players in ~1 day of work.
5. **GitHub Actions CI + AUR `PKGBUILD` (#2 + #14)** *(New)*
   - **Why now:** The repo already has a solid `unittest` + `qmltestrunner` suite (`tests/`), zero CI (`.github/` doesn't exist yet), and manual `./install.sh` installation. Adding CI locks in reliability across Python, QML, and C, and an AUR `PKGBUILD` opens the cleanest distribution channel for KDE Plasma 6 users on Arch/EndeavourOS.
