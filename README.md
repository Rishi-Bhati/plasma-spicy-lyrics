<h1 align="center">ilovelyrics</h1>

<p align="center">
  Live, word-by-word lyrics for KDE Plasma 6.<br>
  In your taskbar, in a popup, or taking over the whole screen.
</p>

![The Word theme playing STAY: lyrics are typed into an old word processor on a CRT monitor, "can't find nobody" is flagged as a double negation, the page turns, and the typo "heh" is corrected to "hey"](docs/word.webp)

Play a song in almost any player and the words light up as they are sung. **It works for 99% of songs**, with nothing to set up per song. Go full screen and pick a theme that does something more fun than scrolling.

## Themes

| Chalk | Brat |
| :---: | :---: |
| ![Chalk theme playing Earrings: hand-drawn words appear one by one](docs/chalk.webp) | ![Brat theme playing Bound 2: one word at a time on lime green](docs/brat.webp) |
| *Earrings* by Malcolm Todd | *Bound 2* by Kanye West |

| Classic | Word |
| :---: | :---: |
| ![Classic theme playing Until I Found You: album art next to the scrolling lyrics](docs/classic.webp) | ![Word theme playing Beautiful Girls: "thougt" gets a red squiggle and is fixed](docs/word-typo.webp) |
| *Until I Found You* by Stephen Sanchez | *Beautiful Girls* by Sean Kingston |

The clip at the top is Word playing *STAY* by The Kid LAROI and Justin Bieber.

- **Word**: the song is typed into a 2003 word processor on a CRT monitor, filmed with a shaky camera. A few times per song it makes a typo, gets the red squiggle and goes back to fix it. A built-in grammar checker judges the lyrics in green: "can't find nobody" gets *Double Negation: anybody*. Grammar checking is English only and works offline.
- **Classic**: album art, blurred backdrop and the full scrolling lyric sheet.
- **Brat**: one lowercase word on lime green. That's it.
- **Chalk**: hand-drawn words in pastels picked from the album cover. They act out what they mean ("fall" drops, "love" beats), and some get a little doodle.

To go full screen, click the lyrics in your taskbar and press the **Cinema Mode** button in the popup. Switch themes from the top right of the full-screen window (move the mouse to show it) or in the widget's settings.

## Features

- **Many lyric sources at once**: LyricsPlus, Better Lyrics, LRCLIB, NetEase and Kugou are asked at the same time. The first good answer is shown right away, usually within a second, and sources are compared with each other so that a wrong version is voted out.
- **Taskbar lyrics** that keep the current word in view, with adjustable width, font size and alignment. Click to open the popup, middle-click to play or pause.
- **Popup** with album art, a scrolling lyric sheet, a seek bar and playback controls. Click a line to jump to it.
- **Timing fixer** for songs whose lyrics are early or late. The fix is remembered for that song.
- **Offline lyrics**: every song you play is saved as a readable `.lrc` file and loads without internet next time. You can drop in your own, or edit them.
- **Karaoke**: the microphone button (popup) or Karaoke button (full screen, `K`) takes the vocals out of the song as it plays. With an NVIDIA GPU and a Python that has `torch` and `demucs`, HT-Demucs separates them live; the song then plays about 0.8 s late and the lyrics follow by the same amount. Without one, a simple center cancel is used. Set the Python in the widget settings under Karaoke. Works with players whose audio stream has "spotify" in its name, including Spotifast.
- **Works with any MPRIS player**: Spotify, VLC, mpv, browsers and more.
- **Spotify Direct** (optional): reads playback from the Spotify Web API and fetches lyrics for upcoming songs early.
- **Easy on the battery**: animation is capped at 60 fps (30 or the full rate of your screen are in the settings), and nothing runs while it is out of sight.
- **Profanity filter**, player priority and hiding when nothing plays.

## Install

You need KDE Plasma 6, Qt 6 WebSockets (`qt6-websockets`), Python 3, `gcc`, `pkg-config` and the systemd headers (part of `systemd-libs` on Arch, `systemd-devel` on Fedora, `libsystemd-dev` on Debian and Ubuntu; elogind and basu work too).

```bash
git clone https://github.com/Wizhill05/ilovelyrics.git
cd ilovelyrics
./install.sh
```

Then right-click your panel, choose **Add or Manage Widgets…**, search for **Spicy Lyrics** (the widget's name in Plasma) and add it.

To update, run `git pull && ./install.sh` and restart Plasma:

```bash
kquitapp6 plasmashell; sleep 2; kstart plasmashell
```

## Full-screen shortcuts

| Key | Action |
| --- | --- |
| `Space` | Play or pause |
| `←` / `→` | Back or forward 5 seconds |
| `P` / `N` | Previous or next song |
| `↑` / `↓` | Lyrics 10 ms earlier or later (`Shift`: 100 ms) |
| Mouse wheel | Scroll through the lyrics. With the timing panel open (`O`): lyrics 50 ms earlier or later (`Shift`: 10 ms, `Ctrl`: 250 ms) |
| `+` / `-` / `0` | Bigger, smaller or default lyric text (Classic theme) |
| `K` | Karaoke on or off |
| `O` | Open the timing panel |
| `T` | Tap when you hear a line start, to set the timing |
| `Backspace` | Reset the song's timing (with the timing panel open) |
| `Esc`, `Q` or `F11` | Leave full screen |

## Your files

Everything is in `~/.local/share/plasma-spicy-lyrics/`:

- `lyrics/`: saved lyrics as `Artist - Title.lrc`. You can change this folder in the settings.
- `offsets.json`: the timing fix for each song.

If a song has the wrong lyrics, press the **retry** button (↻): it takes the lyrics from another source and replaces the saved copy. Press again for the next one. If you had edited the replaced file yourself, your version is kept as `.lrc.bak`.

## Development

Everything the widget runs is in `package/contents/ui/`:

| File | What it does |
| --- | --- |
| `LyricBackend.qml` | Playback state, word timing and the lyric clock |
| `CompactRepresentation.qml`, `FullRepresentation.qml` | Taskbar lyrics and popup |
| `SpicyWordLine.qml` | The word-by-word sweep and glow |
| `SyncPanel.qml` | Timing panel |
| `CinemaWindow.qml` | Full-screen window, shortcuts and the list of themes |
| `ClassicCinemaTheme.qml`, `MinimalCinemaTheme.qml` | Classic and Brat |
| `ChalkCinemaTheme.qml`, `ChalkEngine.js`, `ChalkDoodles.js` | Chalk: letters, poses and doodles |
| `WordCinemaTheme.qml`, `WordEngine.js`, `WordGrammar.js` | Word: the screen, the typing and the grammar rules |
| `tools/lyricsFetch.py` | Finds lyrics: asks all sources, compares them and picks one |
| `tools/lyricsStore.py` | Saved lyrics and timing fixes |
| `tools/spotifyDirect.py` | Spotify Direct |
| `tools/karaoke.py` | Karaoke: moves the player's stream through a vocal remover and back |

`src/lyric-bridge.c` is a small native program that follows your music players over D-Bus (MPRIS) and passes Play, Pause and seek on to them. It and the Python tools talk to the widget over a local WebSocket.

**Adding a theme:** write a QML item with the same properties and signals as `MinimalCinemaTheme.qml`, then add it to `themes` in `CinemaWindow.qml` and to the list in `configGeneral.qml`.

**Editing a shader:** rebuild its compiled copy from `package/contents/ui/shaders/`:

```bash
/usr/lib/qt6/bin/qsb --glsl "100 es,120,150,300 es" --hlsl 50 --msl 12 -o crt.frag.qsb crt.frag
```

**Word's fonts, word list and icons** are generated by `scripts/make_word_assets.py`.

**Tests** (run `./install.sh` first; the pretend players need `python-dbus` and `python-gobject`):

```bash
python3 -m unittest discover -s tests
/usr/lib/qt6/bin/qmltestrunner -platform offscreen -input tests/tst_word.qml
python3 tests/live_fetch.py    # asks the real lyric sources
```

## License

[GPL-3.0](LICENSE). Made by [Wizhill05](https://github.com/Wizhill05); early versions by [Rishi-Bhati](https://github.com/Rishi-Bhati/plasma-spicy-lyrics).

Also used: glyphs from the Liberation fonts (SIL OFL 1.1) and the SCOWL word list (notice in `WordList.js`). Asking several lyric sources at once was inspired by [LyricBar](https://github.com/Wizhill05/LyricBar).
