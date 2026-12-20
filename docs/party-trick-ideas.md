# Party-Trick Feature Brainstorm for `ilovelyrics` (`plasma-spicy-lyrics`)

*Research & design exploration — no code modified. Grounded in the current Plasma 6 / QML / C MPRIS bridge / PipeWire + HT-Demucs architecture.*

---

## Why This Codebase Can Pull Off Tricks Nobody Else Can

Most desktop lyric widgets are glorified scrolling text boxes. `ilovelyrics` already quietly has **five rare superpowers** wired together over a local WebSocket bus (`LyricBackend.qml` ↔ `wsClient.py`):

1. **Syllable/word-level timing + duet/background-vocal structure** (`LyricBackend.qml`, `SpicyWordLine.qml`, `shaders/word.frag`) with an `inInterlude` detector and per-song saved offsets.
2. **Live GPU 4-stem separation & PipeWire stream hijacking** (`tools/karaoke.py`): `Router` moves Spotify/Spotifast streams into a hidden `module-null-sink` (`spicy_lyrics_karaoke`), reads float32 PCM via `parec`, runs `htdemucs` on CUDA over a 7.8 s rolling ring buffer (~810 ms measured lag, compensated by `audioLagNs`), and plays back through `pacat` with click-free `TransitionMixer` dips. **Crucially, `DemucsEngine.process()` (line 436) already computes all 4 stems (`drums`, `bass`, `other`, `vocals`) on every single GPU pass and throws away 3 of them.**
3. **Four high-personality Cinema themes + custom Qt 6 GLSL shaders** (`ClassicCinemaTheme.qml`, `MinimalCinemaTheme.qml`, `ChalkCinemaTheme.qml`, `WordCinemaTheme.qml`, `shaders/{word,crt,chalk,glow}.frag`), including an offline English proofreader (`WordGrammar.js`) and single-stroke expressive vector lettering (`ChalkEngine.js`).
4. **Native C MPRIS bridge + Spotify Direct queue prefetch** (`src/lyric-bridge.c`, `tools/spotifyDirect.py`).
5. **KDE Plasma 6 / Wayland desktop hooks** (`main.qml`, `CinemaWindow.qml`, `RunCommand.qml`, `systemd-inhibit`, `qdbus6`).

The best party tricks combine **two or more** of these superpowers so the result feels impossible for a taskbar widget.

---

## Deep Dive: Evaluating the DJ / Live Stem Mixer Idea Honestly

The user's seed idea — *"maybe like, we can add a DJ feature"* — deserves a blunt technical audit against what `plasma-spicy-lyrics` actually controls.

### What Is Genuinely Impossible (Say No Early)
- **Live tempo / pitch faders (BPM adjustment):** Neither Spotify Direct (`spotifyDirect.py`) nor MPRIS (`src/lyric-bridge.c`) lets you change Spotify's playback speed (`Rate` is ignored/read-only by Spotify and Spotifast). You *could* time-stretch audio locally inside `karaoke.py` with a phase vocoder/WSOLA, **but** Spotify keeps feeding samples at 1.0× speed — speeding up starves the buffer, slowing down grows latency infinitely. True tempo control requires owning the audio file, not tapping a live stream.
- **Two-deck crossfading / beatmatching two songs:** Spotify's API and desktop client only play one track at a time per account. You cannot cue Deck B in headphones while Deck A plays on speakers.
- **Backwards vinyl scratching:** You can briefly scrub backward through the 7.8 s `DemucsEngine.ring` buffer as a 1–2 second "rewind stutter" SFX, but you cannot permanently desync from Spotify's real-time stream without dropping audio or skipping ahead when you release.

### What *Is* Genuinely Feasible (and Surprisingly Awesome)
Because `karaoke.py` already intercepts the live PipeWire audio stream and runs `htdemucs` on the RTX 4060:

1. **Zero-extra-GPU-cost 4-stem live mixing:** In `karaoke.py:436`, `self.model(((self.ring - mean) / std)[None])[0]` returns a `(4, 2, length)` tensor for `model.sources` (`drums`, `bass`, `other`, `vocals`). Right now it indexes `[0, self.vocals]` and computes `part - vocals`. Keeping all 4 stems and outputting a weighted sum `w_d*drums + w_b*bass + w_o*other + w_v*vocals` (or `part - (1 - w_v)*vocals` when only attenuating vocals, to preserve phase clarity) adds **< 1 ms** of GPU tensor math on top of what's already running.
2. **Real-time WebSocket control:** `karaoke.py`'s `watch_ws()` thread (line 860) already polls JSON commands from `LyricBackend.qml` (`{"type": "stop"}`). Adding `{"type": "stems", "vocals": 0.0, "drums": 1.0, "bass": 1.2, "other": 0.5}` or preset macros (`acapella`, `drums_only`, `bass_only`, `karaoke`, `full`) gives instant, smooth per-block gain ramping right from Cinema Mode hotkeys (`1`–`4`).
3. **Local buffer performance FX (no Spotify control needed):** Inside `Pipeline.writer()` / `DemucsEngine.process()`, you control the outgoing PCM stream. You can implement **momentary beat-repeat / stutter loops** (hold a key to loop the last 125 ms / 250 ms / 500 ms slice, then jump back to live audio on release), **DJ filter sweeps** (simple biquad low-pass / high-pass filter in numpy/scipy on the output), and **echo-out / reverb tails** on stem mutes — all with zero extra latency beyond the existing ~810 ms karaoke pipeline.
4. **Live beat/BPM tracking (read-only):** A lightweight onset/tempo tracker (`aubio.tempo` or pure-numpy spectral flux on the isolated `drums` stem!) gives remarkably clean BPM and beat ticks *because you're running beat detection on the isolated drums stem instead of the muddy full mix*. You can't *change* the BPM, but you can sync stutter lengths and visual flashes to the real beat.
5. **CPU-only fallback:** Without CUDA/Demucs, 4-stem separation isn't real-time on CPU (~1.5–4 s per pass). On CPU-only machines, the mixer gracefully degrades to a **3-band DJ Isolator EQ (Low / Mid / High kill switches + Center Vocal Cancel + Filter Sweep)** using lightweight numpy biquad filters at ~0 ms extra lag.

### Verdict on the DJ Idea
**Do NOT build a fake "two-deck DJ turntable"** — Spotify's stream architecture will fight you at every step and feel janky.
**DO build a "Live 4-Stem Performance Console"** (mute/solo vocals/drums/bass/other + momentary stutter/filter FX + stem-driven visuals). That turns a real constraint into a jaw-dropping party trick: hitting one key to drop a live Spotify track to *drums-only* or *acapella* in a room full of friends feels like black magic, and 90% of the hard PipeWire + GPU plumbing is already written and battle-tested in `karaoke.py`.

---

## Ranked Party-Trick Ideas (10 Concepts)

### 1. Live 4-Stem Party Console + Stem-Reactive Cinema + "Blind-Drop"
**One-line pitch:** Turn `karaoke.py`'s already-computed 4 HT-Demucs stems into a live mute/solo soundboard (`1`–`4`), beat-stutter/filter FX pad, and 4-stem audio-reactive visual driver — plus a one-key "Blind-Drop" mode that mutes vocals and blanks the lyrics so the room has to sing the missing line.

- **What users & friends experience:**
  1. Song is playing in Cinema Mode (any theme). Press `K` (or `D` for Stem Deck).
  2. A minimal translucent 4-fader HUD slides up at the bottom: **Vocals (`1`)**, **Drums (`2`)**, **Bass (`3`)**, **Other (`4`)**, plus quick-tap pills: *Acapella*, *Drums Only*, *Karaoke*, *Blind-Drop (`B`)*.
  3. Tap `2` (solo drums) right before a chorus — the room's jaw drops as a live Spotify track strips down to pure percussion while the lyrics keep sweeping. Tap `1` for sudden acapella. Hold `X` for a DJ low-pass underwater sweep.
  4. Hit `B` (**Blind-Drop**): on the next chorus line, vocals auto-mute *and* the lyric words turn into glowing `______` blanks while the beat keeps pumping. Everyone shouts the lyric; 2 seconds later the words slam-reveal.
  5. Meanwhile, the 4 stems' real-time RMS energy streams over WebSocket to drive the themes *in character*: `Classic` album backdrop breathes with **bass**; `Word`'s CRT monitor (`crt.frag`) subtly thumps on **drums**; `Brat` flashes/pulses on snare hits; `SpicyWordLine`'s glow (`word.frag`) intensifies with **vocal** loudness.
- **Why it's unique / memorable:** **9.5 / 10.** No other desktop lyric app combines live 4-stem isolation on Spotify with word-synced lyrics *and* per-stem visual reactivity. The Blind-Drop combo uses both audio stem control and lyric rendering together.
- **How it builds on existing code:**
  - `package/contents/ui/tools/karaoke.py`: keep all 4 stems from `self.model(...)[0]` in `DemucsEngine.process()`, apply smoothed per-stem gain weights, compute per-stem RMS/peak energy every block (~10–20 Hz sub-blocks), and emit `{"type": "stem_energy", "v": ..., "d": ..., "b": ..., "o": ...}` over `wsClient.py`. Accept `{"type": "stems", ...}` in `watch_ws()`.
  - `package/contents/ui/LyricBackend.qml`: expose `stemGains`, `stemEnergy` (`vocals`, `drums`, `bass`, `other`), and `blindDropActive` properties; forward gain commands over `karaokeSocket`.
  - `package/contents/ui/CinemaWindow.qml`: add collapsible Stem Deck HUD + hotkeys `1`–`4`, `Shift+1`–`4` (solo), `B` (Blind-Drop).
  - `package/contents/ui/shaders/{word,crt,chalk}.frag` & themes: wire `stemEnergy` into subtle shader uniforms (`glow`, `shake`, backdrop scale).
- **Effort estimate:** **S–M (2–4 days)**
  - `karaoke.py` 4-stem mixing + RMS telemetry + WS commands: ~0.5 day
  - QML Stem Deck HUD + hotkeys + Blind-Drop masking in `SpicyWordLine.qml`: ~1 day
  - Theme/shader stem-reactivity (Classic/Brat/Chalk/Word) + CPU-only 3-band EQ fallback: ~1–2 days
- **Hard risks / blockers:**
  - **250 ms block granularity:** Stem mute/unmute commands take ~250–800 ms to be heard if applied before `wet_fifo`. *Fix:* Apply gain mixing in `Pipeline.writer()` (or keep 4 stem FIFOs in `TransitionMixer`) so pressing mute/solo responds in **~60 ms** instead of 810 ms! (Huge UX win — keeping 4 tiny float32 ring buffers in `TransitionMixer` costs ~1 MB RAM and makes DJ muting feel instantaneous.)
  - **GPU requirement:** Real 4-stem separation needs CUDA (RTX 4060 handles it easily; already gated in `make_engine`). CPU-only users get the 3-band DJ EQ + Center Cancel + Blind-Drop fallback.
  - **Phase/bleed when summing stems:** `drums + bass + other + vocals` from `htdemucs` has minor phase softness vs the raw mix; when all 4 gains are `1.0`, crossfade directly to dry `part` so "full mix" sounds 100% lossless.
- **Minimal prototype sketch:** Edit `DemucsEngine.process()` to store all 4 stems, wire `1`/`2`/`3`/`4` keys in `CinemaWindow.qml` to send `{"type":"stems", ...}` over `karaokeSocket`, and show 4 minimalist level bars at the bottom of Classic theme. Proves the entire trick in < 150 lines of diff.

---

### 2. Lookahead "SingStar" Pitch-Duel (Using the Buffered Vocal Stem!)
**One-line pitch:** Turn `karaoke.py`'s ~810 ms GPU latency from a drawback into a superpower: extract the original singer's vocal pitch contour 0.8 seconds *before* the user hears it, and project a live SingStar/Rock Band pitch highway over the lyrics to score 1 or 2 singers on any Spotify song.

- **What users & friends experience:**
  1. Toggle **Sing-Along Score** while Karaoke is running.
  2. A translucent horizontal pitch lane appears right above the active `SpicyWordLine`. Because the vocal stem is already separated 810 ms ahead of playback, glowing target pitch bars scroll smoothly in from the right toward the "NOW" playhead — **on any song on Spotify, with zero MIDI files**.
  3. As you sing into the laptop mic, your live pitch trail draws across the target bars, sparking gold when you're within ±50 cents (octave-folded so low/high voices aren't punished). Long held words light up a **"HOLD THE NOTE!"** streak meter.
  4. On duet tracks (`ClassicCinemaTheme.qml`'s `hasDuet`), Singer 1 (left) and Singer 2 (right) get separate score counters and a head-to-head winner screen at the end of the song (S/A/B/C/D rank + funniest off-key line).
- **Why it's unique / memorable:** **10 / 10.** Genuinely mind-blowing engineering. Normally, real-time pitch scoring on arbitrary streaming music is impossible without pre-authored pitch tracks. Exploiting the *existing* HT-Demucs vocal stem + its *existing* 810 ms buffer as a lookahead pitch oracle is something literally nobody else has.
- **How it builds on existing code:**
  - `package/contents/ui/tools/karaoke.py`: on every separated `vocals` block (which is ~810 ms ahead of `pacat` playback!), run fast YIN pitch detection (pure numpy autocorrelation or `aubio.pitch("yinfft")`) at 20 ms hops to produce a timestamped array of `(audio_ms, midi_note, confidence)`.
  - New lightweight mic capture thread (`parec --raw --rate=44100 --channels=1 --format=float32le --latency-msec=20`) in `karaoke.py` (or a sibling `singScore.py` helper over `SimpleWS`) running the same YIN detector on the user's mic, comparing octave-invariant pitch distance against the target curve at `now_ms`.
  - `package/contents/ui/LyricBackend.qml` & `ClassicCinemaTheme.qml`: render the scrolling pitch highway on a QML `Canvas` / `Shape` aligned to `displayPosNs` and `hasDuet` sides.
- **Effort estimate:** **L (5–8 days)**
  - Numpy/aubio YIN pitch extractor on buffered vocal stem + latency alignment: ~1.5 days
  - Mic capture + echo/speaker-bleed mitigation + octave-folded scoring engine: ~2 days
  - QML scrolling pitch ribbon, "Hold the Note" visualizer, duet score HUD & end-of-song scorecard: ~2–3 days
- **Hard risks / blockers:**
  - **Acoustic speaker bleed into laptop mic (BIGGEST RISK):** If friends play music out of laptop speakers and sing into the built-in mic, the mic hears the backing track. Mitigations: (a) recommend wired/Bluetooth mic or headphones for strict pitch mode, (b) enable PipeWire's built-in `libpipewire-module-echo-cancel` (WebRTC AEC) on the capture stream, and (c) use a forgiving ±1 semitone + vocal-presence gate so party mode feels fun, not punishing.
  - **GPU-only for true pitch target:** Without CUDA/HT-Demucs, isolating the reference vocal pitch live is too noisy; CPU-only fallback would be a simpler "Energy / Rhythm Hype Meter" (did you sing during the words?).
  - **Mic permissions / PipeWire default source:** Needs a clean source selector in Settings (or auto-pick `pactl get-default-source`) and clear indicator when mic is live.
- **Minimal prototype sketch:** Add a 40-line numpy YIN pitch tracker inside `karaoke.py` on the already-separated `vocals` stem + `parec` on the default mic, send `(targetMidi, userMidi, hit)` at 30 Hz over WebSocket, and draw two horizontal glowing dots moving vertically on the left edge of `ClassicCinemaTheme.qml`.

---

### 3. "Type the Song" Live Chaos Race (Playable Word Theme)
**One-line pitch:** Turn the repo's already-viral 2003 CRT `Word` theme into a playable pass-the-laptop typing game where *you* race to type the lyrics live as the song plays, while the built-in proofreader mercilessly flags your real typos and grammar crimes.

- **What users & friends experience:**
  1. Open Cinema Mode in the **Word** theme (`WordCinemaTheme.qml`). Press `G` (or click **Take Over Typing**).
  2. The auto-typist stops; the blinking 2003 cursor hands control to your physical keyboard. Ghosted faint gray lyric words appear ahead of the cursor as the song plays.
  3. You frantically type along to the song! Correct letters turn crisp black ink; wrong letters get the authentic jagged red squiggle; falling behind triggers a frantic cursor chase and "Track Changes" strikethroughs on missed words.
  4. The existing `WordGrammar.js` proofreader still chimes in with green underlines and snarky callouts on the song's grammar *plus* your typos.
  5. When the song ends (or you press `Esc`), an authentic Windows XP / Word 2003 **"Readability & Typing Statistics"** modal pops up: WPM, Accuracy %, Longest Streak, Missed Words, and a ridiculous "Grade Level" rating. Pass the laptop to the next friend and try to beat it on *Rap God* or *STAY*.
- **Why it's unique / memorable:** **9 / 10.** The `Word` theme is already the star of `README.md` (`docs/word.webp`). Making it secretly *playable* is an instant "WAIT, YOU CAN ACTUALLY TYPE IN IT?!" crowd-pleaser — and it works on **every single machine** (zero GPU, zero mic, zero audio routing, zero new dependencies).
- **How it builds on existing code:**
  - `package/contents/ui/WordCinemaTheme.qml` & `WordEngine.js`: `WordEngine.js` already lays out every character of every word into page rows/rects with exact timestamps (`buildDocument()`). Adding a `gameMode` flag swaps `stateAt()`'s auto-typed cursor for a user-typed character buffer while keeping the exact same CRT shader (`shaders/crt.frag`), bitmap font (`WordFont.js`), red/green squiggles, and page turns!
  - `package/contents/ui/CinemaWindow.qml`: while `gameMode` is active, temporarily route printable keystrokes to `WordCinemaTheme` instead of global single-letter shortcuts (`K`, `N`, `P`, `O`, `T`, `Space`).
- **Effort estimate:** **S–M (2–3 days)**
  - Input routing & shortcut lock in `CinemaWindow.qml`: ~0.5 day
  - Live typing buffer, ghost-word rendering, typo/miss tracking in `WordEngine.js` / `WordCinemaTheme.qml`: ~1.5 days
  - Word 2003 "Typing Statistics" popup + local per-song high scores in `~/.local/share/plasma-spicy-lyrics/`: ~0.5–1 day
- **Hard risks / blockers:**
  - **Shortcut collision:** `Space` normally pauses playback and `Q`/`P`/`N`/`K`/`O`/`T` are hotkeys in `CinemaWindow.qml`. Must cleanly guard all single-key shortcuts behind `!typingGameActive` (using `Esc` or `Ctrl+Q` to exit game mode).
  - **Non-ASCII / non-English songs:** `WordFont.js` only has bitmap glyphs for Latin characters (`canDraw()` already checks this). Restrict or warn cleanly on non-Latin tracks.
- **Minimal prototype sketch:** Add `property bool playMode: false` to `WordCinemaTheme.qml`, render upcoming line words in `#b0b0b0`, advance the ink cursor on matching `Keys.onPressed` characters, flash red squiggle on mismatch, and show a tiny WPM/accuracy counter in the Word 2003 status bar at the bottom.

---

### 4. Phone QR-Code "Party Remote & Crowd Hype" (Jackbox-Style Companion)
**One-line pitch:** Show a scannable QR code in the corner of Cinema Mode so everyone in the room can connect from their phone browser (zero install) to follow lyrics, switch themes, trigger stem mutes, and fire live reactions/Chalk doodles onto the big screen.

- **What users & friends experience:**
  1. Click **Party Room** in Cinema Mode → a crisp QR code appears in the corner (`http://192.168.x.x:8765`).
  2. Friends scan it on their phones. A sleek mobile web page loads instantly (served directly by a tiny Python stdlib HTTP+WS helper) showing:
     - **Synced pocket lyrics** (great if someone is sitting far from the screen).
     - **Reaction cannon:** tap 🔥 / 💀 / 🎤 / "RUN IT BACK" / "DROP VOCALS" — reactions burst across the big screen (drawn as chalk doodles in Chalk theme, floating sticky notes in Word theme, or neon particles in Classic).
     - **Host-gated DJ/Theme controls:** let guests vote to switch themes (Classic/Brat/Chalk/Word), toggle Karaoke, or fire Blind-Drop on whoever is singing!
- **Why it's unique / memorable:** **9 / 10.** Turns a solo desktop widget into a multi-person living-room experience in 5 seconds flat. Nobody expects a KDE panel plasmoid to host a live Jackbox-style room.
- **How it builds on existing code:**
  - New stdlib-only Python helper `tools/partyServer.py` connecting to `LyricBackend.qml` via `wsClient.py` (same architecture as `spotifyDirect.py` and `karaoke.py`), serving a single embedded HTML/JS mobile page on LAN port (e.g., `8765`) + forwarding phone WebSocket events to QML.
  - `package/contents/ui/CinemaWindow.qml`: QR code overlay (generated in pure JS or tiny SVG from Python) + floating reaction layer (`Repeater` / `Canvas`).
- **Effort estimate:** **M (3–4 days)**
  - `partyServer.py` (stdlib `http.server` + minimal WS server + LAN IP detection): ~1 day
  - Mobile web UI (lyrics view + reaction buttons + optional DJ/theme toggles): ~1 day
  - QML QR overlay + theme-matched reaction animations + host permission toggle: ~1–2 days
- **Hard risks / blockers:**
  - **Firewall / LAN isolation:** Arch/EndeavourOS firewalls (`ufw`/`firewalld`) or guest Wi-Fi AP isolation may block inbound connections on port `8765`. Show a clear LAN URL + "ensure port is open on local Wi-Fi" tip.
  - **Security:** Must use a random per-session 4-character room token in the QR URL, bind only while Party Mode is explicitly toggled on, and gate destructive controls (skip track / seek) behind an opt-in "Allow guests to control playback" switch.
- **Minimal prototype sketch:** 120-line Python script serving a 3-button mobile page (`🔥`, `Karaoke Toggle`, `Switch Theme`) over LAN, relaying JSON messages to `LyricBackend.qml` over `wsClient.py` to pop floating emojis and cycle `cinemaTheme`.

---

### 5. "Lyric Hero" Rhythm-Tap Arcade Overlay
**One-line pitch:** Turn every song's word-level timestamps into an instant Guitar Hero / osu!mania rhythm game — no beatmaps required, with optional 2-player head-to-head battles on duet tracks.

- **What users & friends experience:**
  1. Press `R` in Cinema Mode (Classic or Brat).
  2. A sleek translucent hit-zone appears across the lyric line (or a vertical note lane beside the lyrics). Each upcoming word spawns a glowing note timed to its exact `startNs` (with held-note tails proportional to `endNs - startNs`).
  3. Tap `Space` (or `F`/`J` alternating) right as each word's vocal hits! Perfect (< 45 ms) / Good (< 110 ms) / Miss popups explode on the word, building a combo multiplier that amps up `SpicyWordLine`'s glow radius (`word.frag`).
  4. On duet tracks (`hasDuet`), Player 1 uses `A`/`S` for left-aligned lines and Player 2 uses `K`/`L` for right-aligned lines — instant 2-player couch battle on one keyboard.
- **Why it's unique / memorable:** **8 / 10.** Instant rhythm game on 99% of songs in the world because word-level onset timestamps are already fetched and cached offline.
- **How it builds on existing code:**
  - `package/contents/ui/LyricBackend.qml`: already exposes `tokens` with `startNs`/`endNs` per word and already has tap-timing math (`tapSync()` / `nearestLineStart()`).
  - `package/contents/ui/SpicyWordLine.qml` & `CinemaWindow.qml`: add a rhythm HUD layer + keyboard hit detector checking delta against `displayPosNs`.
- **Effort estimate:** **S–M (2–3 days)**
- **Hard risks / blockers:**
  - **Timing offset sensitivity:** If a song's lyrics are off by 150 ms, hits feel unfair. Fortunately, the existing **Timing Fixer (`O` / `T` tap-sync)** solves this directly — prompt a 1-tap calibration if the user misses 3 words in a row by a consistent delta.
  - **Line-synced fallback:** Only works well on word-synced tracks (`backend.hasWordSync === true`); disable or switch to line-start mode on plain line-synced `.lrc` files.
- **Minimal prototype sketch:** Hook `Space` in a `rhythmMode` flag inside `ClassicCinemaTheme.qml`, measure `|displayPosNs - activeToken.startNs|`, show a floating `PERFECT! x12` badge, and pulse the word glow.

---

### 6. Instant "Viral Lyric Clip" Recorder (15-Second Shareable MP4/WebM)
**One-line pitch:** One button in Cinema Mode captures the last/next 15 seconds of your animated theme (Word typos, Chalk doodles, Brat, or Classic) with live audio into a ready-to-share vertical or widescreen video clip.

- **What users & friends experience:**
  1. A killer chorus or hilarious Word-theme typo is coming up. Press `Shift+R` (or click **Clip 15s**).
  2. A subtle red `REC 0:08` pill ticks in the corner (excluded from the recording if using offscreen/cropped capture, or kept stylishly minimal).
  3. Stop recording → 2 seconds later, a toast pops up: *"Saved `STAY - Word.mp4` — Copied to clipboard!"* Ready to drop straight into Discord, Telegram, or Instagram Reels.
- **Why it's unique / memorable:** **8 / 10.** The repo's own `README.md` proves how shareable these themes are (`docs/word.webp`, `docs/chalk.webp`). Letting users export a crisp 15-second clip *with audio* turns every user into a walking demo for the project.
- **How it builds on existing code:**
  - `ffmpeg` and `parec` are already present on the system (`/usr/bin/ffmpeg`, `/usr/bin/parec`).
  - **Two capture paths:** (a) **QML-native frame grab** (`ShaderEffectSource` / `grabToImage` or a dedicated offscreen `Window` piped to `ffmpeg`) — works reliably on Wayland without portal popups! — muxed with `parec` audio from the default sink monitor; or (b) KDE's `spectacle` / PipeWire screencast portal for full-compositor capture.
- **Effort estimate:** **M (3–4 days)**
- **Hard risks / blockers:**
  - **Wayland screen capture friction:** Direct X11 `x11grab` doesn't work on Plasma 6 Wayland, and `xdg-desktop-portal` screencast prompts a system permission dialog every time unless a restore token is persisted. Using Qt's own `Item.grabToImage()` (or an offscreen QML render script) avoids Wayland portal prompts completely, though capturing at 60 fps in pure QML can drop frames on 4K displays (30 fps at 720p/1080p is much safer).
  - **Audio/video sync:** Must anchor `parec` start timestamp to first frame timestamp so lyrics stay dead-on synced in the exported clip.
- **Minimal prototype sketch:** Add a `ClipRecorder` helper script (`tools/clipRecord.py`) invoked via `RunCommand.qml` that captures 10 seconds of PipeWire monitor audio + frames from a 720p QML `grabToImage` timer at 30 fps and muxes them with `ffmpeg` into `~/Videos/SpicyLyrics/`.

---

### 7. Sentient "Word 2003 Clippy" & Live Lyric Roaster
**One-line pitch:** Add an animated, period-accurate 2003 office assistant ("Lyricy" the paperclip) to the `Word` theme that reacts live to the song's grammar crimes, profanity censors, long instrumental breaks, and karaoke attempts.

- **What users & friends experience:**
  1. Watching *STAY* or *Beautiful Girls* in the `Word` theme. When `WordGrammar.js` flags `"can't find nobody"` as a Double Negation, a tiny animated paperclip pops out of the corner with a pale-yellow speech bubble: *"It looks like you're using a double negative! Would you like help writing a formal breakup letter?"*
  2. When `inInterlude` triggers for > 5 seconds: *"Waiting for the beat drop…"* (taps foot impatiently).
  3. When `profanityFilter` censors a word: *"I've replaced a spicy word to keep this document workplace-appropriate."*
  4. When Karaoke mode is toggled on: *"It looks like you're trying to sing! Tip: Hydrate and blame the timing offset."*
- **Why it's unique / memorable:** **8 / 10.** Pure comedy gold. Effort-to-laugh ratio is off the charts, zero hardware requirements, and it doubles down on the `Word` theme's most beloved gimmick.
- **How it builds on existing code:**
  - `package/contents/ui/WordGrammar.js`: already outputs structured grammar rule IDs (double negation, gonna/wanna, ain't, etc.).
  - `package/contents/ui/WordCinemaTheme.qml` & `CinemaWindow.qml`: already know `inInterlude`, `backend.karaokeState`, `backend.profanityFilter`, and `WordEngine.js` typo events.
- **Effort estimate:** **S (1–2 days)** — pure QML/JS + a tiny sprite sheet or vector canvas drawing.
- **Hard risks / blockers:**
  - **Don't overstay the welcome:** Needs a strict cooldown (e.g. max 1 quip every 25–30 seconds) and a toggle in Settings so it stays charming instead of spammy.
- **Minimal prototype sketch:** Draw a simple animated paperclip on a small `Canvas` overlay in `WordCinemaTheme.qml` that listens to grammar-flag events from `WordEngine.js` and pops a classic yellow tooltip bubble for 4 seconds.

---

### 8. Chalk Theme "Live Doodle Board" (Draw Alongside the Song)
**One-line pitch:** Let users (or friends on a touchscreen/trackpad/mouse) draw directly onto the `Chalk` theme's chalkboard in matching album-art pastels while the acting words dodge or interact with your doodles.

- **What users & friends experience:**
  1. Open Cinema Mode in the **Chalk** theme (`ChalkCinemaTheme.qml`).
  2. Click-and-drag anywhere on the board to sketch in the exact dusty chalk texture (`shaders/chalk.frag`) and album-extracted pastel palette.
  3. Your strokes gently fade out after 20 seconds (like erasing the board) or stay pinned for the whole song, with a one-key `C` "chalkboard eraser sweep" animation.
  4. Bonus: press a number key to stamp built-in `ChalkDoodles.js` art (hearts, lightning, stars, crowns) right on the beat!
- **Why it's unique / memorable:** **7.5 / 10.** Effortless, tactile, and makes `Chalk` feel like a real physical chalkboard at a house party.
- **How it builds on existing code:**
  - `package/contents/ui/ChalkCinemaTheme.qml`, `ChalkEngine.js`, `ChalkDoodles.js`, `shaders/chalk.frag`: the chalkboard rendering pipeline and stroke shader already exist; adding a user-stroke polyline array rendered through the exact same chalk pass makes hand-drawn doodles indistinguishable from the engine's own art.
- **Effort estimate:** **S (1–2 days)**
- **Hard risks / blockers:**
  - **Idle cursor / controls:** `CinemaWindow.qml` wakes the top-right controls on pointer movement (`pointerMoved()`). While actively dragging a chalk stroke, suppress the controls fade-in so the UI doesn't clutter the board.
- **Minimal prototype sketch:** Add a `MouseArea` in `ChalkCinemaTheme.qml` recording `[x, y]` strokes into a JS array and painting them onto the existing chalk `Canvas` with the active pastel color.

---

### 9. KDE Plasma "Whole-Desktop Music Takeover" (Ambient Wallpaper + Multi-Screen Sync)
**One-line pitch:** Break out of the widget box: sync your entire KDE Plasma 6 desktop wallpaper, KWin accent color, and secondary monitors to the playing song — including a dedicated "TV = Lyrics, Laptop = Controls/DJ Deck" dual-screen party layout.

- **What users & friends experience:**
  1. Toggle **Ambient Desktop Mode** (even without fullscreen Cinema Mode): when a song changes, Plasma's accent color and/or blurred album-art wallpaper smoothly shift to match the album cover.
  2. Plug into a living-room TV over HDMI and hit **Dual-Screen Party Mode**: the TV opens fullscreen `CinemaWindow` (Classic/Chalk/Word) with zero UI chrome, while your laptop screen stays free showing the **Control Deck** (next/prev, lyrics search/retry, timing fixer, stem faders, Blind-Drop button) so guests never see you fumbling with settings on the TV!
- **Why it's unique / memorable:** **8 / 10.** The dual-screen "TV = Stage, Laptop = Booth" mode is *genuinely* useful at a party AND shows off KDE Plasma 6 / Qt multi-`Screen` capabilities (`CinemaWindow.qml` already tracks `screenName`).
- **How it builds on existing code:**
  - `package/contents/ui/main.qml` & `CinemaWindow.qml`: already has `cinemaScreen` and `Qt.application.screens`; adding a screen-picker to spawn `CinemaWindow` on the external HDMI display while keeping `FullRepresentation` (or a dedicated Booth window) on the primary screen is very clean.
  - `qdbus6 org.kde.plasmashell /PlasmaShell evaluateScript` (verified installed) or `plasma-apply-colorscheme` for optional ambient desktop tinting.
- **Effort estimate:** **M (2–3 days)** for Dual-Screen Stage/Booth; **+1–2 days** for Plasma wallpaper/accent sync.
- **Hard risks / blockers:**
  - **Wayland window placement:** Under Wayland, `Window` cannot arbitrarily set `x`/`y` coordinates to jump monitors, *except* `Window.screen = Qt.application.screens[i]` before `showFullScreen()` generally works on KWin 6 (must be tested on multi-monitor KWin Wayland).
  - **Wallpaper flicker / disk writes:** Changing Plasma's wallpaper on every track change via `evaluateScript` can cause a brief stutter or wear if not debounced; better suited as an opt-in "Ambient Mode" with a 2-second debounce.
- **Minimal prototype sketch:** Add a "Show Cinema on Screen…" dropdown in `FullRepresentation.qml` enumerating `Qt.application.screens` and assigning `win.screen` before opening `CinemaWindow`.

---

### 10. "Lyric Wrapped" & Live Listening Stats Card (Local, Zero-Cloud)
**One-line pitch:** Quietly log every song played (already tracked by `lyricsStore.py` / `LyricBackend.qml`) into a tiny local SQLite/JSON ledger and generate an interactive, theme-styled "Party Recap / Desktop Wrapped" poster on demand — including top artists, most-karaoke'd songs, and most-repeated lyric words.

- **What users & friends experience:**
  1. After a 2-hour hangout or a month of listening, click **Session Recap** in the popup.
  2. A slick Brat- or Classic-styled summary screen rolls through: *"Tonight's Party: 24 songs · 14 minutes of Karaoke · Most-sung word: 'LOVE' (47×) · Top Artist: Kanye West."*
  3. One click copies the card as a PNG to share in the group chat.
- **Why it's unique / memorable:** **6.5 / 10.** Nice delighter and great for the end of a party night, though less of an immediate *live* "whoa!" party trick than the top ideas.
- **How it builds on existing code:**
  - `package/contents/ui/tools/lyricsStore.py`: already manages `~/.local/share/plasma-spicy-lyrics/` and already saves `.lrc` files locally — word-frequency analysis comes for free from the saved `.lrc` corpus!
- **Effort estimate:** **S–M (2 days)**
- **Hard risks / blockers:**
  - **Privacy:** Must stay 100% local with a "Clear history" button and opt-in logging toggle.
- **Minimal prototype sketch:** Append `(timestamp, artist, title, karaoke_used)` to `~/.local/share/plasma-spicy-lyrics/history.jsonl` on track play > 30 s, and render a 3-stat "Session Recap" view in `FullRepresentation.qml`.

---

## Top 3 Ranking & Opinionated #1 Recommendation

| Rank | Idea | Party-Trick Wow | Effort | Risk | GPU / Mic Needed? |
| :---: | :--- | :---: | :---: | :---: | :--- |
| **1** | **Live 4-Stem Party Console + Stem-Reactive Cinema + Blind-Drop** | **9.5 / 10** | **S–M** | **Low** | GPU for 4 stems (CPU gets 3-band EQ + Blind-Drop) |
| **2** | **Lookahead "SingStar" Pitch-Duel (Vocals-Stem Oracle)** | **10 / 10** | **L** | **Med–High** | GPU + Mic (speaker-bleed care needed) |
| **3** | **"Type the Song" Live Chaos Race (Playable Word Theme)** | **9 / 10** | **S–M** | **Very Low** | **None** (100% of users!) |

### Build First: **#1 — Live 4-Stem Party Console + Stem-Reactive Cinema + Blind-Drop**

**Why this wins on Demo Impact vs. Effort vs. Risk:**
1. **Unfair architectural advantage:** `karaoke.py` is *already* running `htdemucs` on the RTX 4060 and computing all 4 stems every 250 ms — and literally discarding `drums`, `bass`, and `other` on line 436. Unlocking them is the highest-leverage ~100-line upgrade in the entire repository.
2. **Three party tricks in one cohesive feature:** You get (a) the **DJ Stem Soundboard** (drop any live Spotify track to *Drums Only* or *Acapella* with one keypress, plus momentary filter/stutter FX), (b) **true 4-stem audio-reactive visuals** across all four themes (CRT shaking on drums, album backdrop breathing on bass, word glow pulsing on vocals), and (c) **Blind-Drop** (auto-muting vocals + blanking the lyrics for the room to shout the chorus).
3. **Low risk, zero new dependencies, clean stepping stone:** Unlike live mic pitch-scoring (#2), it has zero acoustic feedback/echo headaches in a loud room with speakers, requires zero new Python packages, and builds the exact 4-stem WebSocket plumbing that makes adding **Lookahead SingStar Pitch-Duel (#2)** dramatically easier as a follow-up.
4. **Honest fallback for CPU-only users:** Non-GPU users aren't left out — they still get Blind-Drop, 3-band EQ kill switches, and FFT-based audio-reactive themes.

*(If you want a second quick weekend win that works for 100% of users without touching audio at all, build **#3 — "Type the Song" in the Word Theme** right after.)*
