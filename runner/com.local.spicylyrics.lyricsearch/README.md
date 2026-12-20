# Spicy Lyrics KRunner Plugin (`com.local.spicylyrics.lyricsearch`)

Offline KRunner search across locally saved Spicy Lyrics (`~/.local/share/plasma-spicy-lyrics/lyrics/*.lrc` and `.sync/*.json`).

## Plasma 6 Runner Format Note

Inspection of the Plasma 6 system environment (`/usr/share/plasma/runners` absent; `kpackagetool6 --list-types` lists no `Plasma/Runner` KPackage type; `/usr/share/krunner/dbusplugins/` and `libKF6Runner.so.6` implement `KRunner::DBusRunner` via `org.kde.krunner1`) shows that KDE Plasma 6 removed declarative QML/JavaScript `Plasma/Runner` KPackages. Non-C++ runners in Plasma 6 use the **`X-Plasma-API=DBus2`** `.desktop` plugin + D-Bus activation service format implementing `org.kde.krunner1`.

This directory includes:
- `metadata.json` — KPlugin-compatible metadata descriptor for `com.local.spicylyrics.lyricsearch`.
- `com.local.spicylyrics.lyricsearch.desktop` — Plasma 6 `DBus2` runner descriptor (`X-Plasma-API=DBus2`).
- `com.local.spicylyrics.lyricsearch.service` — D-Bus session activation file.
- `spicylyrics_runner.py` — `org.kde.krunner1` D-Bus service (also supports `--query "..."` for CLI testing).

## Behavior

- **Query (`Match`)**: Scans `~/.local/share/plasma-spicy-lyrics/lyrics/.sync/*.json` and `*.lrc` headers for case-insensitive substring matches on song title or artist (minimum 2 characters, optional `lyrics ` trigger prefix), capped at **20 results**, with **zero network calls** and bounded O(1) memory (reads one metadata header/JSON at a time and retains at most 20 result records).
- **Activation (`Run`)**: Because `org.kde.krunner1` natively supports `Run(matchId, actionId)`, activating a match opens the `.lrc` file with `xdg-open` (falling back to copying the path if `xdg-open` is unavailable). A secondary `"copy"` action copies the `.lrc` file path via `wl-copy` / `xclip` / `xsel`.

## Manual Installation

```sh
mkdir -p ~/.local/share/krunner/dbusplugins ~/.local/share/dbus-1/services
cp runner/com.local.spicylyrics.lyricsearch/com.local.spicylyrics.lyricsearch.desktop ~/.local/share/krunner/dbusplugins/
cp runner/com.local.spicylyrics.lyricsearch/spicylyrics_runner.py ~/.local/share/krunner/dbusplugins/
chmod +x ~/.local/share/krunner/dbusplugins/spicylyrics_runner.py
cp runner/com.local.spicylyrics.lyricsearch/com.local.spicylyrics.lyricsearch.service ~/.local/share/dbus-1/services/
kquitapp6 krunner || true
```
