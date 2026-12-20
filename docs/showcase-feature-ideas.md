# Showcase ("WOW") Feature Research for `ilovelyrics` (`plasma-spicy-lyrics`)

*Research & product strategy report — read-only pass; no existing files modified. Grounded in the current Plasma 6 / QML / GLSL / C MPRIS bridge / PipeWire + HT-Demucs codebase and real-world music/visualizer benchmarks.*

---

## Reframing the Brief

The goal is **not** a party game or novelty gimmick. It is **one unmistakable, demo-able product capability** — unique to this codebase — that makes someone watching over your shoulder for 10 seconds say *"wait, how the hell is it doing that?"* Usefulness is a bonus; showcase quality is the bar.

### Explicitly Excluded (Over-Indexed in `docs/party-trick-ideas.md`)
- **Playable "Type the Song" typing race**, **"Lyric Hero" rhythm-tap arcade**, and **SingStar pitch-scoring duels** — fun once, but read as mini-games rather than a jaw-dropping music product.
- **Phone QR-code Jackbox remote / crowd reaction cannon** — party-room utility, not a core product wow.
- **Sentient Word 2003 Clippy / lyric roaster** and **Chalk live doodle board** — cute Easter eggs, not headline capabilities.

### Why Only This Codebase Can Pull Off Magic
Most lyric widgets (Spotify's built-in view, [Spicy Lyrics Mobile](https://github.com/TheX24/Spicy-Player), [AMLL](https://github.com/amll-dev/applemusic-like-lyrics), [YouLyPlus](https://github.com/ibratabian17/YouLyPlus/releases)) only have timed text and a browser/UI layer. Most audio visualizers ([Kurve / plasma-audio-visualizer](https://github.com/luisbocanegra/plasma-audio-visualizer), CAVA) only see the muddy mixed FFT. `plasma-spicy-lyrics` combines **five rare primitives** over one local WebSocket bus:

1. **Word/syllable timing + duet/background-vocal structure** (`LyricBackend.qml`, `SpicyWordLine.qml`, `shaders/word.frag`, `inInterlude`).
2. **Live GPU 4-stem HT-Demucs separation over a hijacked PipeWire stream with an ~810 ms lookahead buffer** (`tools/karaoke.py`) — all 4 separated stems (`vocals`, `drums`, `bass`, `other`) exist in VRAM *before* the audio hits the speakers.
3. **Four high-craft Cinema themes with custom Qt 6 GLSL shaders** (`shaders/{word,crt,chalk,glow}.frag`) and procedural engines (`WordEngine.js`, `ChalkEngine.js`).
4. **Native C MPRIS bridge + Spotify Direct queue prefetch** (`src/lyric-bridge.c`, `tools/spotifyDirect.py`) — knows what song is coming *next* before the current one ends.
5. **Deep KDE Plasma 6 / Wayland integration** (`CinemaWindow.qml`, `systemd-inhibit`, multi-`Screen`, `qdbus6`).

---

## Audit of the Uncommitted Stem Backend Already in the Tree

Before evaluating ideas, here is an honest assessment of the uncommitted work currently in the working tree (`package/contents/ui/tools/karaoke.py`, `package/contents/ui/LyricBackend.qml`, `tests/test_karaoke.py`):

### What Already Works (Real Head Start)
- **Lossless 4-stem mixing math (`karaoke.py:405`):** `mix_with_gains(part, stems, gains, std, mean)` starts from exact `part` and adds `(g - 1.0) * (stem * std + mean)`. All gains at `1.0` returns `part` bit-identically (no phase-sum softness), vocals at `0.0` is exact karaoke, and muting the other three isolates acapella. Verified by 4 unit tests in `tests/test_karaoke.py` (`StemMixTests`).
- **Live WebSocket control & QML API (`LyricBackend.qml:69, 1186`):** `stemGains`, `stemEnergy`, `stemsAvailable`, `setStemGain()`, `setStemPreset()` (`full`, `karaoke`, `acapella`, `drums`, `bass`), and `toggleStem()` are wired end-to-end to `karaoke.py`'s `watch_ws()` thread and `stem_telemetry()` thread.

### Three Architectural Gaps to Fix Before Any Stem Showcase Feels "Magic"
1. **Visual telemetry arrives ~600–810 ms *too early*:** `DemucsEngine.process()` writes `self.stem_levels` immediately after inference, *before* the block enters `TransitionMixer.wet_fifo`. Because `wet_fifo` buffers ~0.6–0.8 s ahead of `pacat`, any shader or meter bound directly to `backend.stemEnergy` will flash ~0.7 s *before* the drum hit is heard. **Fix:** Attach a small array of sub-block stem envelopes to each block queued into `TransitionMixer` and emit them from `Pipeline.writer()` as each 1024-frame (23 ms) chunk is written to `pacat` (accounting for `OUT_MS = 70 ms`).
2. **Gain changes have ~600–810 ms lag + hard block boundaries:** Because `mix_with_gains()` runs *before* `wet_fifo`, pressing Mute Drums or Solo Vocals takes ~0.8 s to take effect and steps abruptly on a 250 ms boundary. **Fix:** Buffer `part` + the 4 stem tensors/arrays through `TransitionMixer` (~2 MB RAM for 1 s of float32 stereo) and run `mix_with_gains()` inside `Pipeline.writer()` with a ~15 ms linear gain ramp. Response drops from **~810 ms to ~70 ms** and feels like hardware.
3. **10 Hz single-block RMS smears transients:** One RMS scalar over a 250 ms block flattens 25 ms kick/snare hits. Computing ~10 sub-blocks (25 ms each, ~40 Hz) per 250 ms Demucs pass gives razor-sharp drum hits and smooth vocal swells.

---

## Ranked Showcase Feature Ideas (8 Candidates)

| Rank | Feature | 10-Sec WOW | Feasibility | Effort | Hardware / Platform Scope |
| :---: | :--- | :---: | :---: | :---: | :--- |
| **1** | **Stem-Aware Living Cinema (Per-Instrument Reactive Shaders)** | **9.8 / 10** | **High** | **M** | Best on CUDA GPU; FFT-band fallback on CPU |
| **2** | **Live 4-Stem Audio X-Ray (Instant Stem Isolation + FX)** | **9.5 / 10** | **Very High** | **S–M** | CUDA GPU for 4 stems; 3-band EQ + Center on CPU |
| **3** | **Lookahead Vocal Melody Ribbon ("See the Voice Before You Hear It")** | **9.5 / 10** | **Med–High** | **M–L** | CUDA GPU (exploits existing 810 ms vocal buffer) |
| **4** | **Queue-Prefetched "Broadcast" Theme Transitions** | **8.5 / 10** | **High** | **S–M** | Any machine (Spotify Direct; graceful fallback on MPRIS) |
| **5** | **Desktop-Wide Ambient Takeover + Dual-Screen "Stage & Booth"** | **8.2 / 10** | **Med–High** | **M** | Any KDE Plasma 6 machine (shines with 2nd screen / TV) |
| **6** | **Word-Synced Live Translation & Pronunciation (In-Character)** | **8.0 / 10** | **High** | **M** | Any machine (zero GPU) |
| **7** | **One-Tap 15-Second Wayland Showcase Clip Exporter** | **7.8 / 10** | **Medium** | **M** | Any machine with `ffmpeg` + PipeWire |
| **8** | **Live "Lyric Lens" Annotations & Duet Split-Stage** | **7.0 / 10** | **Medium** | **M** | Any machine (needs external annotation source) |

---

### 1. Stem-Aware Living Cinema ("Each Instrument Physically Drives a Different Part of the World")
**The 10-second demo:**
You play a bass-and-drum-heavy track in Cinema Mode (normal full mix — no gimmicks, no faders even open). In **Word** mode, the 2003 CRT monitor subtly jolts and its phosphor bloom flares on every snare hit, the dark room haze warms and swells with the bassline, and the glowing words/cursor pulse strictly with the singer's voice. Switch to **Classic**: the swirling album backdrop breathes with the bass, the album cover punches on kicks, and `word.frag` makes whispered words barely shimmer while belted chorus notes blaze. Then you mute the drums for 3 seconds: the CRT instantly stops shaking while the bass still breathes the backdrop and the words still glow with the voice.
**Friend's reaction:** *"Wait—how does it know the difference between the kick drum, the bass, and the singer's voice?! Every visualizer I've ever seen just bounces to volume!"*

**Why only THIS codebase can do it:**
Every desktop visualizer ([Kurve](https://github.com/luisbocanegra/plasma-audio-visualizer), CAVA) and lyric enhancer ([YouLyPlus](https://github.com/ibratabian17/YouLyPlus/releases) beat pulse) only reads the combined mix or FFT bands where kicks collide with bass and vocals collide with guitars. Even dedicated stem-visualizer startups like [Loopwalk](https://loopwalk.io/audio-reactive-visualizer) explicitly document that *"Live, there's no time to separate stems, so the analysis estimates them"* — requiring minutes of offline cloud processing per uploaded file. Because `plasma-spicy-lyrics` already runs HT-Demucs live on a local GPU over PipeWire and owns custom GLSL shaders (`word.frag`, `crt.frag`, `chalk.frag`), it is the only desktop music experience that can drive **distinct visual physics from real separated instruments live on any Spotify stream**.

**What to build:**
- `package/contents/ui/tools/karaoke.py`:
  - Allow running Demucs in **"Listen / Full Mix" mode** (`all gains = 1.0`, lossless pass-through via `mix_with_gains`) so stem reactivity works during normal listening, not just karaoke.
  - Compute 25 ms sub-block RMS + simple drum onset/transient peak per stem, queued alongside audio in `TransitionMixer` and emitted from `Pipeline.writer()` at ~30–40 Hz so visuals lock to speaker output within ~20 ms.
- `package/contents/ui/LyricBackend.qml`: expose smoothed `stemEnergy` + fast `drumHit` transient pulse (auto-normalized with a rolling peak tracker so quiet acoustic tracks and loud EDM both look great).
- Theme & shader hooks (minimal uniform additions, recompile `.qsb` via `/usr/lib/qt6/bin/qsb`):
  - `ClassicCinemaTheme.qml` + `SpicyWordLine.qml` (`shaders/word.frag`): `bass` modulates swirl backdrop scale/speed; `drums` triggers subtle album-art kick pulse; `vocals` modulates `glowStrength` and `peakLift` so the lyrics literally light from the singer's voice instead of only the clock.
  - `WordCinemaTheme.qml` (`shaders/crt.frag`): `drums` adds micro-impulse to `shot` camera roll/offset and shutter flicker; `bass` warms `haze` flare; `vocals` drives subtle CRT beam intensity.
  - `ChalkCinemaTheme.qml` (`shaders/chalk.frag`): `drums` kicks chalk dust grain (`seed`/`radius` burst); `vocals` slightly boosts stroke opacity/thickness.
  - `MinimalCinemaTheme.qml` (Brat): sharp micro-scale snap on `drumHit` + subtle font breath on `vocals`.
- **New deps:** None.

**Effort:** **M (3–4 days)** (1 day for writer-synced sub-block telemetry + rolling AGC normalization; 2–3 days tuning all 4 themes so reactivity feels tasteful and cinematic rather than seizure-inducing).

**Risks / blockers:**
- **GPU requirement:** True 4-stem reactivity requires CUDA (`demucs-cuda`). *Mitigation:* On CPU-only machines, run a tiny 30-line numpy 3-band FFT + center-vocal-energy estimator in `CenterEngine` so non-GPU users still get good (just less surgical) reactivity.
- **810 ms startup dip:** Turning on live stem telemetry still routes audio through the PipeWire null sink with a brief ~115 ms dip. Keep it opt-in ("Live Audio Reactivity") or auto-enable seamlessly when Cinema Mode opens.
- **Over-animation / visual fatigue:** Aggressive shaking ruins readability. Cap amplitudes strictly (e.g., 1–3% scale, 0.3° CRT roll) and honor WCAG-safe flash rates.

**Weekend prototype:**
Sync `stem_energy` emission to `Pipeline.writer()` in `karaoke.py` at 25 ms sub-blocks, then wire just two bindings: (1) `vocals` → `SpicyWordLine.glowStrength` in `ClassicCinemaTheme.qml`, and (2) `drums` → `shot` micro-shake in `WordCinemaTheme.qml`. Play one song and toggle drums off/on to prove the magic in < 120 lines.

---

### 2. Live 4-Stem Audio X-Ray ("Deconstruct Any Live Song on the Fly")
*(The DJ/Stem Seed, Evaluated Through the Showcase Lens)*

**The 10-second demo:**
A friend picks *any* song on Spotify — no pre-downloading, no preparation. You open Cinema Mode, tap `S` (or hover to reveal a sleek translucent 4-bar **Stem X-Ray** pill at the bottom: **Vocals · Drums · Bass · Other**), and press `1` to solo **Vocals**. Instantly, the entire band disappears mid-sentence and the studio-clean vocal floats alone in the room while the words sweep across the screen. Press `2`: pure isolated drums. Press `3`: isolated bassline. Press `0`: the full lossless track slams back in. Optional hold-key (`X`) sweeps a DJ low-pass underwater filter over the mix.
**Friend's reaction:** *"WAIT A SECOND. That's live Spotify?! You just muted the guitar and drums on a streaming song from your Linux taskbar?!"*

**Why only THIS codebase can do it:**
[Algoriddim djay Pro's Neural Mix](https://www.algoriddim.com/neural-mix) (Apple Design Award 2024) and VirtualDJ require paid subscriptions and full DJ deck apps; [StemCut](https://www.stemcut.app/) runs Demucs offline and takes minutes per track; [Apple Music Sing](https://support.apple.com/guide/iphone/sing-along-with-apple-music-iphe16e0f316/ios) only offers a single vocal slider and no drums/bass/other isolation. `plasma-spicy-lyrics` already has the PipeWire stream hijacker, CUDA HT-Demucs engine, and uncommitted 4-stem mixing backend (`karaoke.py`, `LyricBackend.qml`) wired directly to synced lyrics.

**What to build:**
- `package/contents/ui/tools/karaoke.py`:
  - Move `mix_with_gains()` from `DemucsEngine.process()` into `Pipeline.writer()` (buffering `part` + 4 stems in `TransitionMixer`) with a 15 ms per-sample gain ramp so mute/solo responds in **~70 ms** instead of ~810 ms.
  - Optional: add a 20-line numpy biquad low-pass filter (`X` key momentary underwater sweep) + soft reverb/echo tail on vocal/drum mute so cutting a stem sounds like a studio console instead of a hard gate.
- `package/contents/ui/CinemaWindow.qml` (and optional new `StemDeck.qml`):
  - Minimalist glass HUD (hidden until toggled with `D`/`S` or hovered when Demucs is running) showing 4 live vertical level meters (powered by `backend.stemEnergy`) that double as clickable mute/solo faders, plus one-click pills (*Full · Karaoke · Acapella · Drums · Bass*).
  - Hotkeys: `1`–`4` toggle stems, `Shift+1`–`4` solo stem, `0` reset to lossless full mix.
- **New deps:** None (optional `scipy.signal` only if adding fancy reverb, though pure numpy biquad needs zero deps).

**Effort:** **S–M (2–3 days)** — because the uncommitted diff already covers `mix_with_gains()`, `stemGains`, `stemEnergy`, `setStemPreset()`, and tests!

**Risks / blockers:**
- **GPU-only for 4 stems:** CPU HT-Demucs cannot run in real time. On non-GPU machines, fall back cleanly to a 3-band EQ isolator (Low / Mid / High) + Center Vocal Cancel so the console still works honestly.
- **Stream matching:** Currently intercepts streams matching `"spotify"` (including Spotifast); extending `--match` to follow the active MPRIS player's PipeWire stream name makes it work on Firefox/YouTube Music/mpv too.
- **Cannot do tempo/BPM/two-deck DJing:** Spotify's live stream runs at fixed 1.0× speed and one track at a time — never promise turntables or crossfading two tracks.

**Weekend prototype:**
Keep the existing uncommitted `karaoke.py` + `LyricBackend.qml` diff, move `mix_with_gains()` to `Pipeline.writer()` for instant response, and add a 90-line translucent 4-pill bar + `1`–`4` / `Shift+1`–`4` hotkeys to `CinemaWindow.qml`.

---

### 3. Lookahead Vocal Melody Ribbon ("See the Singer's Voice Drawn in the Air Before You Hear It")
**The 10-second demo:**
Play a song with an expressive vocal (Adele, Billie Eilish, Frank Ocean, Whitney Houston, SZA). Behind or weaving through the active lyric line in Classic theme floats a luminous, gossamer silk ribbon — like a live musical calligraphy stroke. Every vibrato wobble, falsetto leap, and melisma run **enters from the right ~0.8 seconds before you hear it**, sweeping across the exact "NOW" cursor as the singer hits each note, brightening and thickening with vocal loudness. No scores, no grades, no microphone, no game UI — pure synesthetic beauty.
**Friend's reaction:** *"Hold on… it's drawing the exact melody and vibrato BEFORE she even sings it?! How does it know the notes of a random Spotify song?!"*

**Why only THIS codebase can do it:**
Pitch-tracking a full stereo mix is notoriously noisy (guitars, synths, and bass fool pitch detectors constantly). And even if you could pitch-track live, a normal visualizer can only draw the *past*. Because `plasma-spicy-lyrics` (a) isolates a **clean GPU vocal stem** and (b) intentionally holds **~810 ms of lookahead buffer** compensated by `audioLagNs`, it is literally sitting on a **0.8-second window into the future of the isolated human voice**. Turning an engineering constraint (GPU latency) into a visual time-machine is peak software magic.

**What to build:**
- `package/contents/ui/tools/karaoke.py`:
  - Inside `DemucsEngine.process()`, run a fast vectorized numpy YIN (or autocorrelation/CMNDF) pitch estimator on the newly separated `vocals` stem at 20 ms hops (~12 points per 250 ms block, < 2 ms CPU time).
  - Emit timestamped `(offset_ms, midi_pitch, confidence, rms)` frames over WebSocket with their exact `audioPos` anchor so QML knows which points are in the *future* (0 to +810 ms ahead of the speakers) vs *now* vs *past*.
- `package/contents/ui/LyricBackend.qml`: ring buffer storing the last 2 s + next 0.8 s of pitch points, exposed to themes.
- `package/contents/ui/ClassicCinemaTheme.qml` (new `VocalRibbon.qml` using Qt Quick `Shape` / `Canvas` or a lightweight GLSL ribbon shader):
  - Smooth Catmull-Rom spline colored by the album art palette; future segment (+0 to +810 ms) renders as a delicate translucent preview trace, igniting into a bright glowing stroke right at the playhead and fading gracefully behind it.
  - Auto-scales Y-axis to the song's rolling vocal range (min/max MIDI note) so bass-baritones and sopranos both fill the ribbon gracefully.
- **New deps:** None (vectorized numpy YIN is ~35 lines; `numpy` is already imported in `karaoke.py`).

**Effort:** **M–L (4–5 days)** (1.5 days for clean numpy YIN + octave-jump median filter + timestamp sync; 2.5–3 days for a genuinely gorgeous, anti-aliased Qt Quick/GLSL ribbon).

**Risks / blockers:**
- **GPU-only:** Requires CUDA HT-Demucs; cannot be faked cleanly on a raw mix without `vocals` separation.
- **Pitch jitter / rap / harmonies:** Spoken-word rap or heavy vocal harmonies produce low pitch confidence. *Fix:* Gate the ribbon smoothly on YIN `confidence > 0.75` and `rms > threshold` so unpitched/spoken moments gracefully dissolve into a soft horizontal breath line instead of jagged noise.
- **Visual clutter:** Must sit tastefully behind or in a dedicated band below the active line so it elevates rather than obscures `SpicyWordLine`.

**Weekend prototype:**
Add a 35-line numpy YIN pitch extractor on `stems["vocals"]` in `karaoke.py`, stream `(ts, midi, conf, rms)` over WebSocket, and draw a glowing scrolling polyline across the bottom third of `ClassicCinemaTheme.qml` with a vertical "NOW" glow line showing the ~0.8 s future preview.

---

### 4. Queue-Prefetched "Broadcast" Theme Transitions ("Zero-Cut Living Music Video")
**The 10-second demo:**
Watch a playlist transition from one song to the next in Cinema Mode. Instead of an abrupt snap and a 1-second blank/loading screen, during the last 4 seconds of the song:
- In **Word (CRT)**: the cursor finishes the last line, hits `Ctrl+Enter` for a page break (or opens a crisp `File → New`), types the *next* song's title header right as the beat drops, and starts typing verse 1 on millisecond zero.
- In **Chalk**: a physical felt chalkboard eraser sweeps across the board in a cloud of pastel dust as the outro fades, leaving a fresh slate in the *next* album's extracted pastel palette.
- In **Classic**: the swirling album backdrop smoothly cross-melts from the current cover's colors into the *upcoming* cover's colors while a subtle glass *"Up Next"* badge glides in.
**Friend's reaction:** *"Whoa, it feels like an actual directed TV channel, not a widget!"*

**Why only THIS codebase can do it:**
`tools/spotifyDirect.py:495` *already* polls `/v1/me/player/queue` and prefetches upcoming tracks' lyrics into `lyricsStore.py`, and `LyricBackend.qml` already tracks `lengthNs` vs `audioPosNs`. Almost no lyric app uses queue-ahead metadata to choreograph **in-character, shader-driven inter-song transitions**.

**What to build:**
- `package/contents/ui/tools/spotifyDirect.py`: include `nextTrack: { title, artist, cover, durationMs }` in the WebSocket track payload when `_prefetch_worker` inspects the queue.
- `package/contents/ui/LyricBackend.qml`: expose `nextTitle`, `nextArtist`, `nextCover`, and `secondsRemaining` (also preload the next cover image in a hidden `Image` so texture decode is 0 ms at track change).
- `ClassicCinemaTheme.qml`, `WordCinemaTheme.qml`, `ChalkCinemaTheme.qml`: trigger a 3–4 s outro/intro choreography when `secondsRemaining <= 4 && nextTitle !== ""`.
- **New deps:** None.

**Effort:** **S–M (2–3 days)**.

**Risks / blockers:**
- **Spotify Direct only (for queue):** Plain MPRIS does not expose the upcoming queue. *Mitigation:* On MPRIS-only players, still perform a sleek 400 ms cross-dissolve / chalk-wipe transition on track change (just without the pre-end anticipation).
- **User skips early or shuffles:** Queue order can change if the user manually clicks a different song; cancel/reset the transition cleanly if the actual next `sp_id` doesn't match `nextTrack`.

**Weekend prototype:**
Send `nextTrack` from `spotifyDirect.py` to `LyricBackend.qml`, preload its cover in `ClassicCinemaTheme.qml`, and cross-fade the swirling backdrop colors + show an "Up Next" glass pill during the final 5 seconds of each song.

---

### 5. Desktop-Wide Ambient Takeover + Dual-Screen "Stage & Booth" Mode
**The 10-second demo:**
Two killer moments in one KDE-native showcase:
1. **Always-On Ambient Desk:** Leave music playing on your KDE Plasma 6 desktop; Plasma's system accent color smoothly shifts to match the album art (like [ZWall](https://github.com/TheHolyOneZ/ZWall)), and after 2 minutes of mouse idle while music plays, Cinema Mode fades in automatically as a living screensaver (holding `systemd-inhibit` so the monitor stays awake). Move the mouse → it gracefully recedes back to your desktop.
2. **Dual-Screen Stage & Booth:** Connect a TV or second monitor → click **Send Cinema to HDMI-1**. The TV shows pure, zero-chrome Cinema Mode (Classic/Chalk/Word), while your laptop screen stays usable with a sleek **Booth Panel** (upcoming queue, click-to-jump lyric sheet, timing offset, theme switcher, and stem controls) — guests only ever see the pristine stage.
**Friend's reaction:** *"Your entire Linux desktop just turned into a living album cover—and you're controlling the TV from your laptop like a concert booth!"*

**Why only THIS codebase can do it:**
Native Plasma 6 / Qt 6 `Window.screen` + `CinemaWindow.qml`'s existing `systemd-inhibit` lock + `RunCommand.qml` + `qdbus6` access to Plasma/KWin. Electron/Spicetify apps cannot natively orchestrate KDE Plasma accent colors, Plasma idle-screensaver takeover, and multi-monitor Wayland stage windows from a taskbar plasmoid.

**What to build:**
- `package/contents/ui/main.qml` & `CinemaWindow.qml`: add a screen selector (`Qt.application.screens`) so `CinemaWindow` can target a secondary display (`win.screen = targetScreen` before `showFullScreen()`), plus a "Screensaver / Ambient Auto-Launch" idle timer (via `org.freedesktop.ScreenSaver.GetSessionIdleTime` or KIdleTime) that opens Cinema Mode while playing and dismisses on input.
- `package/contents/ui/FullRepresentation.qml`: when Cinema is open on a *different* screen, show a compact "Stage Controls" header (theme switcher, stem deck, sync nudge, close stage).
- Optional Ambient Accent helper (`tools/ambientPlasma.py`): extract dominant vibrant color from album cover and apply via `plasma-apply-colorscheme` / `kwriteconfig6` with a 2 s debounce and automatic restore when playback stops.
- **New deps:** None (`qdbus6`, `plasma-apply-colorscheme`, `systemd-inhibit` are standard on Plasma 6).

**Effort:** **M (3–4 days)**.

**Risks / blockers:**
- **Wayland multi-monitor placement:** On KWin 6 Wayland, `Window.screen = targetScreen` before `showFullScreen()` works reliably for fullscreen windows, though moving an *already-visible* window across screens requires closing and re-opening the `Loader` on the new screen.
- **Plasma accent flicker:** Changing Plasma's global accent color triggers a brief Qt palette repaint across open KDE apps; must be strictly opt-in, debounced (~2 s), and automatically restored on pause/exit.

**Weekend prototype:**
Add a "Cinema Display" picker in `FullRepresentation.qml` listing `Qt.application.screens`, assign `win.screen` in `CinemaWindow.qml`, and add an idle-auto-cinema toggle so the widget doubles as an ambient music display.

---

### 6. Word-Synced Live Translation & Pronunciation (Styled In-Character Per Theme)
**The 10-second demo:**
Play a K-pop, J-pop, Spanish, or Hindi/Punjabi track. Right alongside the original script, a crisp phonetic pronunciation guide sweeps word-by-word so you can actually read/sing it, and a subtle translated line sits beneath it. Switch to **Word (CRT)** theme: the original lyrics type onto the page while the English translation pops into authentic **Word 2003 "Track Changes / Review Comment" margin bubbles** on the right!
**Friend's reaction:** *"No way—Apple Music only just added lyric translation on iOS 26, and yours puts it in Word 2003 review comments?!"*

**Why only THIS codebase can do it:**
Look at `package/contents/ui/tools/lyricsFetch.py:169`: `elif role not in ("x-translation", "x-roman"):` — **the TTML sources this repo already fetches literally include `x-translation` and `x-roman` spans that are currently thrown away!** Unlike [Apple Music on iOS 26](https://support.apple.com/guide/iphone/sing-along-with-apple-music-iphe16e0f316/ios) or [YouLyPlus](https://github.com/ibratabian17/YouLyPlus/releases), `plasma-spicy-lyrics` can render translations *in character* inside its signature Word and Chalk themes.

**What to build:**
- `package/contents/ui/tools/lyricsFetch.py` & `lyricsStore.py`: stop discarding `x-translation` and `x-roman` spans in `parse_ttml()`; persist them in `.lrc` sidecar/extended tags. Add an optional free translation/romanization fallback (e.g., keyless DeepL/Google Translate endpoint or local `pykakasi`/`hangul-romanize` when TTML lacks them).
- `ClassicCinemaTheme.qml`, `SpicyWordLine.qml`, `WordCinemaTheme.qml`: toggleable `L` hotkey ("Translation / Pronunciation") rendering synchronized romanization above/below the line in Classic, and Word 2003 margin comment callouts in Word theme.
- **New deps:** None for TTML-embedded translations/romanizations; optional lightweight Python fallback for missing tracks.

**Effort:** **M (3–4 days)**.

**Risks / blockers:**
- **Coverage inconsistency:** Not all TTML tracks include `x-translation`/`x-roman`; an on-demand fallback needs caching in `~/.local/share/plasma-spicy-lyrics/` so it doesn't hit rate limits or stall playback.
- **Word theme bitmap font:** `WordFont.js` is Latin-only (`canDraw()`), so non-Latin scripts in Word theme must show the *romanized* text on the main page and the *translation* in the margin bubble (which actually fits the 2003 aesthetic brilliantly!).

**Weekend prototype:**
Preserve `x-translation` and `x-roman` in `lyricsFetch.py:169`, pass them through `LyricBackend.qml`, and display a toggleable translation sub-line in `ClassicCinemaTheme.qml` + Word-theme margin callout.

---

### 7. One-Tap 15-Second Wayland Showcase Clip Exporter
**The 10-second demo:**
A jaw-dropping chorus, Word-theme typo, or stem-solo moment hits. Press `Shift+R` → a subtle recording dot ticks for 15 seconds (or until you press `Shift+R` again) → 2 seconds later, a crisp 1080p MP4 (16:9 or 9:16 vertical Reels crop) with perfectly synced audio lands in `~/Videos/SpicyLyrics/` and is copied to your clipboard, ready to paste into Discord or Telegram.
**Friend's reaction:** *"You literally have a built-in music-video exporter inside your taskbar widget?!"*

**Why only THIS codebase can do it:**
The repo's own `README.md` (`docs/word.webp`, `docs/chalk.webp`) proves that short clips of these themes are instant viral showpieces. On KDE Plasma 6 Wayland, normal screen recording requires fiddling with OBS or clicking through `xdg-desktop-portal` dialogs every time. Capturing directly from Qt Quick (`Item.grabToImage()` or an offscreen QML render) + PipeWire `parec` monitor + `ffmpeg` skips Wayland portal friction completely.

**What to build:**
- New `tools/clipRecord.py` spawned via `RunCommand.qml`: records PipeWire default-sink monitor audio via `parec`, receives raw PNG/RGBA frames from a 30 fps Qt `grabToImage()` loop (or pipes from a dedicated offscreen `ShaderEffectSource` readback) and muxes with `ffmpeg` (`h264`/`aac`), then copies file URI via `wl-copy`.
- `CinemaWindow.qml`: `Shift+R` hotkey + minimal REC indicator (hidden from the captured sub-tree) + aspect toggle (16:9 / 9:16).
- **New deps:** System `ffmpeg` and `wl-copy` (already standard on Arch/Plasma 6).

**Effort:** **M (3–4 days)**.

**Risks / blockers:**
- **Frame-grab overhead on 4K displays:** Calling `Item.grabToImage()` on a 4K window at 30 fps stalls the main UI thread. *Fix:* Capture from a downscaled 1280×720 (or 720×1280 vertical) `ShaderEffectSource` so GPU readback stays fast and smooth.
- **A/V sync:** Must timestamp the first grabbed frame against `parec` start and pass `-itsoffset` to `ffmpeg` so word-sweeps stay frame-accurate.

**Weekend prototype:**
Add a 10-second 720p@30fps `ShaderEffectSource.grabToImage()` loop in `CinemaWindow.qml` piped to `tools/clipRecord.py` (`parec` + `ffmpeg`) to produce one clean MP4 with audio.

---

### 8. Live "Lyric Lens" Annotations & Duet Split-Stage
**The 10-second demo:**
Listening to a dense hip-hop or indie track in Classic Cinema Mode, press `I` (or click a line): the backdrop dims slightly and a sleek editorial glass card slides in explaining the sample, metaphor, or reference behind that exact line — while on duet tracks (`hasDuet`), Singer 1 and Singer 2 get distinct album-derived color washes that swell on their side of the screen as each singer takes the mic.
**Friend's reaction:** *"Oh that's actually super slick—like Genius Behind the Lyrics baked into a gorgeous desktop player."*

**Why only THIS codebase can do it:**
Combines `LyricBackend.qml`'s exact active line + `hasDuet` (`opposite`) metadata with Cinema Mode's full-screen editorial layout.

**What to build:**
- New `tools/lyricExplain.py` (cached locally in `~/.local/share/plasma-spicy-lyrics/`) fetching Genius annotations or running an optional local/API summary per song.
- `ClassicCinemaTheme.qml`: `I` hotkey glass drawer + subtle left/right ambient wash tied to `line.opposite` on duet tracks.
- **New deps:** External API / scraping dependency for Genius annotations (fragile without an API token).

**Effort:** **M (3 days)**.

**Risks / blockers:**
- **Fragile annotation sources:** Genius web scraping breaks frequently and official API tokens require user setup; without annotations, the feature degrades to an LLM call with latency/cost.
- **Lower instant wow:** Reading a paragraph of text is slower and less visceral than seeing/hearing live stem physics.

**Weekend prototype:**
Build the Duet Split-Stage ambient wash in `ClassicCinemaTheme.qml` (zero external deps, ~40 lines) + a stubbed `I` glass drawer backed by a simple Genius search fetch.

---

## Honest Assessment: Where the DJ / Stem Idea Ranks Under This Lens

Under the corrected *"make someone say WOW in 10 seconds"* brief, **the DJ seed transforms — and splits into two very different verdicts**:

1. **As a "DJ Turntable / Beatmatching" feature: DO NOT BUILD (Dead Last).**
   Spotify's Web API and MPRIS expose a single fixed-1.0× stream. You cannot pitch/tempo-bend (`Rate` is ignored), cue a second track in headphones, or beatmatch two songs. Building fake turntables or a faux DJ deck would fight the platform and feel gimmicky instead of magical.
2. **As "Live Stem X-Ray + Stem-Driven Living Cinema" (#1 and #2 above): IT GENUINELY WINS — NOT BY ANCHORING, BUT BY PHYSICS.**
   Stepping back and comparing every alternative honestly (translations, ambient desktop takeover, queue transitions, clip export, lyric lens), **nothing else triggers the same visceral disbelief** as showing a friend a live Spotify stream and proving — both to their *eyes* and their *ears* — that your KDE taskbar widget is deconstructing the song into **Vocals, Drums, Bass, and Other in real time on your GPU**.
   - Even better: the uncommitted backend (`mix_with_gains()`, `stemGains`, `stemEnergy`, `setStemPreset()`, `StemMixTests`) already put you ~60% of the way to the finish line. Fixing its three latency/sync gaps (writer-stage mixing, writer-synced 25 ms sub-block envelopes, lossless full-mix pass-through) unlocks **both #1 and #2 from the exact same pipeline**.

---

## Final Conviction: #1 Recommendation, Runner-Up, and What to Cut

### #1 Recommendation (Build This): **Live Stem Cinema — Combining #1 (Stem-Aware Living Cinema) + #2 (Live 4-Stem Audio X-Ray)**
Ship these two together as **one unified signature capability** ("Live Stem Cinema"), because they share the exact same upgraded `karaoke.py` pipeline and multiply each other's wow factor:
- **Passive Wow (always on in Cinema Mode):** The 4 Cinema themes come alive with true per-instrument physics — **bass** breathes the Classic backdrop and CRT room haze, **drums** pulse the album cover / jolt the CRT camera / burst Chalk dust, and **vocals** literally drive the word-sweep glow in `word.frag`.
- **Active 10-Second Demo Proof (`1`–`4` / Stem X-Ray HUD):** Tap one key to drop a live Spotify track to *Acapella*, *Drums Only*, or *Bass Only* with ~70 ms hardware-like response — and watch the exact corresponding visual layer drop out in lockstep while the others keep moving. That proves beyond a shadow of a doubt that the visuals aren't a fake FFT trick.
- **Why it wins:** Unmatched 10-second disbelief, zero new Python dependencies, builds directly on the uncommitted stem backend already in the repo, and degrades gracefully on CPU-only machines (3-band EQ + FFT-reactive visuals).

### Runner-Up (Phase 2 on the Exact Same Pipeline): **#3 — Lookahead Vocal Melody Ribbon**
Once `karaoke.py` is already streaming writer-synced stem data, adding a 35-line numpy YIN pitch tracker on the ~810 ms buffered `vocals` stem to draw the singer's upcoming vibrato and melisma ribbon *before you hear it* is the single most poetic, jaws-on-the-floor follow-up in the entire list. It turns an unavoidable GPU latency buffer into a visual time machine nobody else can copy.

*(If you ever want a zero-GPU, zero-audio showcase win that works for 100% of users on day one, **#4 Queue-Prefetched Broadcast Transitions** or **#6 In-Character Word-Synced Translations** are the cleanest non-GPU picks.)*

### What to Cut
- **Cut all party-game framing** (typing race, rhythm-tap, SingStar scoring, Jackbox phone remote, Clippy roaster, doodle board) — they dilute the product's craft and turn a sleek, high-taste music showcase into a novelty toy.
- **Cut two-deck DJ / BPM / scratching ideas** — structurally impossible on a single fixed-rate Spotify stream.
- **Cut Lyric Lens (#8)** for now — fragile external annotation scraping and weak 10-second visual shock compared to live GPU stem magic.
