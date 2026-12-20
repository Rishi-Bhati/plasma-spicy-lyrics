import QtQuick
import QtWebSockets

// Everything the views show: the song, its lyrics and the lyric clock.
//
// Helpers (contents/ui/tools) report over a local WebSocket:
//   lyricBridge       which MPRIS player plays what, where it is, and Play / Pause / seek
//   lyricsFetch.py    the lyrics of one song (saved copy or online), started per song
//   spotifyDirect.py  the same for Spotify on another device, over the Web API (optional)
Item {
    id: root

    property string players: ""
    property string profanityFilter: "none" // none | partial | full
    // The highest rate the lyric clock (and with it the lyrics) is redrawn at. 0 = every frame.
    property int maxFps: 60
    // Some view is on screen that moves with the lyric clock.
    property bool animationNeeded: true
    // Lyric timing. Positive = lyrics shown earlier. The total offset is the default from the
    // settings plus a per-song correction that is saved (lyricsStore.py offset-*) and restored
    // whenever the song plays again.
    property int globalOffsetMs: 0
    property int trackOffsetMs: 0
    readonly property int trackOffsetLimitMs: 30000
    readonly property int offsetMs: globalOffsetMs + trackOffsetMs
    readonly property double offsetNs: offsetMs * 1000000
    // Karaoke plays the song this much later than the player reports it (see karaoke.py).
    readonly property double audioLagNs: karaokeState === "running" ? karaokeDelayMs * 1000000 : 0
    // Player position -> lyric clock.
    readonly property double clockShiftNs: offsetNs - audioLagNs
    // Where the audio actually is (displayPosNs is the lyric clock, i.e. audio + offset).
    readonly property double audioPosNs: Math.max(0, displayPosNs - offsetNs)
    property double appliedOffsetNs: 0
    property string trackOffsetFor: ""   // trackId whose per-song offset trackOffsetMs belongs to
    property bool trackOffsetLoaded: false
    property bool trackOffsetTouched: false // user changed it before the saved value arrived
    property var trackOffsetCache: ({})  // trackId -> ms (this session)
    property var pendingOffsetSave: null
    property var tapSamples: []
    // Bumped on every offset change so UIs can show a short "saved" confirmation.
    property int offsetChangeSerial: 0

    property bool spotifyEnabled: false
    property string spotifyClientId: ""
    property string spotifyClientSecret: ""
    readonly property bool spotifyWanted: spotifyEnabled && spotifyClientId.trim() !== ""

    // Local lyric store ("Save lyrics locally for offline playback")
    property bool saveLyrics: true
    property string lyricsSaveDir: "~/.local/share/plasma-spicy-lyrics/lyrics"
    readonly property string effectiveSaveDir: saveLyrics ? (lyricsSaveDir.trim() !== "" ? lyricsSaveDir.trim() : "~/.local/share/plasma-spicy-lyrics/lyrics") : ""

    readonly property string bridgePath: toolPath("lyricBridge")
    readonly property string spotifyScriptPath: toolPath("spotifyDirect.py")
    readonly property string fetchScriptPath: toolPath("lyricsFetch.py")
    readonly property string storeScriptPath: toolPath("lyricsStore.py")
    readonly property string karaokeScriptPath: toolPath("karaoke.py")
    readonly property string chordsScriptPath: toolPath("chordsFetch.py")

    // ---- Karaoke ----------------------------------------------------------------------------
    // Vocals are taken out of the playing song live (tools/karaoke.py). Not saved: it is off
    // again after a restart.
    property bool karaokeWanted: false
    property string karaokePython: ""       // a Python with torch + demucs; empty = python3
    property string karaokeEngine: "auto"    // auto | demucs | center
    property string karaokeState: "off"      // off | loading | waiting | running | error
    property string karaokeEngineName: ""    // demucs-cuda | demucs-cpu | center
    property string karaokeMessage: ""
    property int karaokeDelayMs: 0
    // Live stem gains for the Cinema stem deck (vocals 0 = karaoke, the daemon default).
    property var stemGains: ({ "vocals": 0, "drums": 1, "bass": 1, "other": 1, "guitar": 1, "piano": 1 })
    property var stemSources: []  // stem names the running daemon actually separates
    // Per-stem RMS levels delayed by karaokeDelayMs to align visuals with speaker output.
    property var stemEnergy: ({ "vocals": 0, "drums": 0, "bass": 0, "other": 0, "guitar": 0, "piano": 0 })
    property var _stemEnergyQueue: []
    // Pitch points from the vocals stem, scheduled (+karaokeDelayMs) to when heard.
    property var pitchPoints: []
    property bool pitchRibbonOn: true
    property bool showTranslation: true
    property var _pitchQueue: []
    readonly property bool stemsAvailable: karaokeState === "running"
        && karaokeEngineName.indexOf("demucs") === 0
    property int karaokePid: 0
    property string karaokeCmd: ""
    property bool karaokeUsedFallback: false
    property int karaokeRechecks: 0
    property string karaokeProbeCmd: ""
    property var karaokeSocket: null
    readonly property string karaokeTip: {
        switch (karaokeState) {
        case "loading": return i18n("Karaoke: starting the vocal remover");
        case "waiting": return i18n("Karaoke: waiting for the player to play");
        case "running":
            return karaokeEngineName === "center"
                ? i18n("Karaoke on (simple vocal cancelling). Click to turn off")
                : i18n("Karaoke on: vocals removed on the GPU, lyrics follow %1 s later. Click to turn off",
                       (karaokeDelayMs / 1000).toFixed(1));
        case "error": return i18n("Karaoke failed: %1", karaokeMessage);
        default: return i18n("Karaoke: take the vocals out of the song");
        }
    }

    // Any program (or web page) can open a connection to a local port. Only helpers that know this
    // key, which is part of the URL they are started with, are listened to.
    readonly property string serverKey: randomKey()
    readonly property string serverUrl: server.url && server.url.toString() !== ""
        ? server.url.toString().replace(/\/+$/, "") + "/" + serverKey : ""

    property bool connected: false
    property bool helperBroken: false // lyricBridge keeps failing to start
    property bool stopping: false
    property int cmdSeq: 0

    property var mprisSocket: null
    property var spotifySocket: null
    property var fetchSocket: null
    property int bridgePid: 0
    property int spotifyPid: 0
    property string bridgeCmd: ""
    property string spotifyCmd: ""
    property int bridgeFailures: 0
    property int spotifyFailures: 0

    // ---- What the views show ----------------------------------------------------------------

    property string activeSource: "mpris" // "mpris" | "spotify"
    property string lastActiveSource: "mpris"
    property bool spotifyAuthNeeded: false

    property string trackId: ""
    property string title: ""
    property string artist: ""
    property string artistsDisplay: ""
    property string album: ""
    property string coverUrl: ""
    property double lengthNs: 0
    // What Play/Pause shows. Follows a click at once; `sourceStatus` is what the player says.
    property string status: "Stopped" // Playing | Paused | Stopped
    property string sourceStatus: "Stopped"

    property var lines: []
    property int activeLineIndex: -1
    property bool hasWordSync: false
    property bool fromStore: false // lyrics shown come from the local saved copy
    property string lyricState: "" // getting | found | missing | offline
    property string provider: ""   // where the lyrics came from
    readonly property string providerName: providerNames[provider] || provider
    property bool offline: false
    property bool retrying: false

    readonly property var providerNames: ({
        "lyricsplus": "LyricsPlus", "betterlyrics": "Better Lyrics", "lrclib": "LRCLIB",
        "netease": "NetEase", "kugou": "Kugou", "simpmusic": "SimpMusic"
    })

    readonly property bool isPlaying: status === "Playing"
    readonly property bool hasTrack: trackId !== "" && status !== "Stopped"
    // The lyrics only move while the music really does, never on the strength of a click.
    readonly property bool clockRunning: isPlaying && sourceStatus === "Playing"
    readonly property string alt: {
        if (!hasTrack) {
            return "";
        }
        if (lines.length === 0) {
            return lyricState === "getting" || lyricState === "" ? "getting" : "no_lyric";
        }
        if (!isPlaying) {
            return "paused";
        }
        const cur = activeLineIndex >= 0 ? lines[activeLineIndex] : null;
        return cur && cur.text !== "" ? "lyric" : "music";
    }

    // Position reported by the source and the wall clock at that moment
    property double serverPosNs: 0
    property double serverStampMs: 0
    property double displayPosNs: 0

    property string statusHoldValue: "" // requested by a click, not confirmed yet

    property var mprisState: makeEmptyState()
    property var spotifyState: makeEmptyState()

    function makeEmptyState() {
        return {
            trackId: "",
            player: "",
            title: "",
            artist: "",
            artistsDisplay: "",
            artists: [],
            album: "",
            coverUrl: "",
            url: "",
            text: "",
            status: "Stopped",
            statusSinceMs: 0,
            lengthNs: 0,
            serverPosNs: 0,
            serverStampMs: 0,
            lines: [],
            rawLines: "",
            hasWordSync: false,
            lyricState: "",
            fromStore: false,
            provider: "",
            authNeeded: false
        };
    }

    function randomKey() {
        let s = "";
        while (s.length < 32) {
            s += Math.random().toString(36).slice(2);
        }
        return s.slice(0, 32);
    }

    function toolPath(name) {
        return decodeURIComponent(Qt.resolvedUrl("tools/" + name).toString().replace(/^file:\/\//, ""));
    }

    function shellQuote(value) {
        return "'" + String(value).replace(/'/g, "'\\''") + "'";
    }

    function formatTimeNs(ns) {
        const totalSecs = Math.max(0, Math.floor(ns / 1000000000));
        const mins = Math.floor(totalSecs / 60);
        const secs = totalSecs % 60;
        return mins + ":" + (secs < 10 ? "0" : "") + secs;
    }

    function isSpotifyMprisPlayer(playerName) {
        const p = String(playerName || "").toLowerCase();
        return p.indexOf("spotifast") !== -1 || p.indexOf("spotify") !== -1;
    }

    // ---- Profanity filter -------------------------------------------------------------------

    readonly property var profanity: {
        const letter = "[a-z0-9_\\u00c0-\\u1fff\\u3040-\\uffff]"; // this JS engine has no \p{L}
        return new RegExp("(^|(?!" + letter + ").)("
            + "(?:mother|bull|horse|dumb|jack|bad)?(?:fuck|shit)" + letter + "*|(?:dumb|jack|bad)?ass(?:es|holes?)?|"
            + "bitch" + letter + "*|nigg(?:as?|az|ers?)|cunts?|dick(?:s|heads?)?|cocks?|cocksuck" + letter + "*|"
            + "puss(?:y|ies)|whores?|sluts?|bastards?|fag(?:s|gots?)?|wank" + letter + "*|twats?|pricks?|tits|titties|"
            + "goddamn" + letter + "*)(?!" + letter + ")", "gi");
    }

    function censorText(text) {
        if ((root.profanityFilter !== "partial" && root.profanityFilter !== "full") || text === "") {
            return text;
        }
        return text.replace(root.profanity, (m, before, word) => before + (root.profanityFilter === "full"
            ? "*".repeat(word.length)
            : word.charAt(0) + "*".repeat(Math.max(1, word.length - 2)) + word.charAt(word.length - 1)));
    }

    // ---- Lyric lines ------------------------------------------------------------------------

    // Timed words of a line (or of its background vocals) as display tokens
    function timedTokens(rawWords, timeNs, nextTimeNs) {
        const realWords = [];
        for (let j = 0; j < rawWords.length; j++) {
            const w = rawWords[j];
            if (Number(w.start) === -1 && Number(w.end) === -1) {
                continue;
            }
            const rawStr = String(w.word || "");
            const trimmed = rawStr.replace(/\s+$/, "");
            if (trimmed === "") {
                continue;
            }
            const nextIsSep = (j + 1 < rawWords.length)
                && Number(rawWords[j + 1].start) === -1
                && Number(rawWords[j + 1].end) === -1;
            const hasSpaceAfter = /\s$/.test(rawStr) || (nextIsSep && !trimmed.endsWith("-"));
            realWords.push({
                text: censorText(trimmed),
                startNs: Number(w.start ?? timeNs),
                rawEndNs: Number(w.end || 0),
                hasSpaceAfter: hasSpaceAfter
            });
        }

        const tokens = [];
        for (let k = 0; k < realWords.length; k++) {
            const rw = realWords[k];
            let endNs = rw.rawEndNs;
            if (endNs <= rw.startNs) {
                if (k + 1 < realWords.length && realWords[k + 1].startNs > rw.startNs) {
                    endNs = realWords[k + 1].startNs;
                } else {
                    const maxTail = Math.max(280000000, Math.min(nextTimeNs - rw.startNs, 3500000000));
                    endNs = rw.startNs + maxTail;
                }
            }
            tokens.push({
                text: rw.text,
                startNs: rw.startNs,
                endNs: Math.max(rw.startNs + 120000000, endNs),
                hasSpaceAfter: rw.hasSpaceAfter && (k + 1 < realWords.length)
            });
        }
        return tokens;
    }

    function normalizeLines(rawLines, totalLengthNs) {
        if (!Array.isArray(rawLines) || rawLines.length === 0) {
            return { lines: [], hasWordSync: false };
        }

        let anyWordSync = false;
        const out = [];

        for (let i = 0; i < rawLines.length; i++) {
            const item = rawLines[i];
            const timeNs = Number(item.time || 0);
            const nextTimeNs = (i + 1 < rawLines.length)
                ? Number(rawLines[i + 1].time || 0)
                : (totalLengthNs > timeNs ? totalLengthNs : timeNs + 5000000000);
            const lineText = censorText(String(item.line || "").trim());
            const rawWords = Array.isArray(item.words) ? item.words : [];

            const tokens = timedTokens(rawWords, timeNs, nextTimeNs);
            if (tokens.length > 0) {
                anyWordSync = true;
            } else if (lineText !== "") {
                // Line-synced fallback: span the full line window weighted by word length
                const parts = lineText.split(/\s+/).filter(p => p.length > 0);
                const rawGap = Math.max(400000000, nextTimeNs - timeNs);
                const usableGap = rawGap > 600000000 ? rawGap - 180000000 : rawGap;
                let totalChars = 0;
                let totalWeight = 0;
                for (let k = 0; k < parts.length; k++) {
                    totalChars += parts[k].length;
                    totalWeight += parts[k].length + 1.5;
                }
                const estCap = Math.max(4500000000, Math.min(11000000000, totalChars * 160000000 + 800000000));
                const span = rawGap > 11000000000 ? Math.min(usableGap, estCap) : usableGap;
                let acc = 0;
                for (let k = 0; k < parts.length; k++) {
                    const w = parts[k].length + 1.5;
                    const s = timeNs + (span * acc) / totalWeight;
                    acc += w;
                    const e = timeNs + (span * acc) / totalWeight;
                    tokens.push({
                        text: parts[k],
                        startNs: s,
                        endNs: Math.max(s + 120000000, e),
                        hasSpaceAfter: k + 1 < parts.length
                    });
                }
            }

            // Background vocals ("(ooh)", echoes): a smaller line of their own under the main one
            const bgTokens = (tokens.length > 0 && Array.isArray(item.bg)) ? timedTokens(item.bg, timeNs, nextTimeNs) : [];

            let lineEndNs = tokens.length > 0
                ? Math.max(tokens[tokens.length - 1].endNs, Math.min(nextTimeNs, timeNs + 8000000000))
                : nextTimeNs;
            if (bgTokens.length > 0) {
                lineEndNs = Math.max(lineEndNs, bgTokens[bgTokens.length - 1].endNs);
            }

            out.push({
                index: i,
                timeNs: timeNs,
                nextTimeNs: nextTimeNs,
                endNs: lineEndNs,
                text: lineText,
                tokens: tokens,
                bgTokens: bgTokens,
                translation: String(item.translation || ""),
                roman: String(item.roman || ""),
                // Duets: the second singer's lines sit on the right
                opposite: Boolean(item.opposite)
            });
        }

        return { lines: out, hasWordSync: anyWordSync };
    }

    function computeActiveLineIndex(posNs) {
        const arr = root.lines;
        if (!arr || arr.length === 0) {
            return -1;
        }
        const target = posNs + 60000000;
        if (target < arr[0].timeNs) {
            return -1;
        }
        let lo = 0;
        let hi = arr.length - 1;
        let ans = 0;
        while (lo <= hi) {
            const mid = (lo + hi) >> 1;
            if (arr[mid].timeNs <= target) {
                ans = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        return ans;
    }

    function setStateLines(st, rawLines) {
        const raw = JSON.stringify(rawLines);
        if (raw === st.rawLines) {
            return; // the same lyrics again (checked against other sources): keep what is on screen
        }
        const norm = normalizeLines(rawLines, st.lengthNs);
        st.rawLines = raw;
        st.lines = norm.lines;
        st.hasWordSync = norm.hasWordSync;
    }

    function clearStateLyrics(st) {
        st.lines = [];
        st.rawLines = "";
        st.hasWordSync = false;
        st.lyricState = "";
        st.fromStore = false;
        st.provider = "";
    }

    onProfanityFilterChanged: {
        for (const st of [root.mprisState, root.spotifyState]) {
            if (st.rawLines !== "") {
                const raw = JSON.parse(st.rawLines);
                st.rawLines = "";
                setStateLines(st, raw);
            }
        }
        applyActiveState();
    }

    // ---- Timing offsets ---------------------------------------------------------------------

    // Apply an offset change to the lyric clock right away (no glide), so the effect of every
    // nudge is visible immediately, also while paused.
    onClockShiftNsChanged: {
        const d = root.clockShiftNs - root.appliedOffsetNs;
        root.appliedOffsetNs = root.clockShiftNs;
        if (d !== 0) {
            root.displayPosNs = root.displayPosNs + d;
            root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
        }
    }

    onTrackIdChanged: {
        Qt.callLater(root.loadTrackOffset);
        root.clearChords();
    }

    function offsetArgs(artist, title) {
        return " --artist " + shellQuote(artist) + " --title " + shellQuote(title);
    }

    function trackArtist() {
        return root.artist !== "" ? root.artist : root.artistsDisplay;
    }

    function loadTrackOffset() {
        const id = root.trackId;
        if (id === root.trackOffsetFor) {
            return;
        }
        flushOffsetSave();
        root.tapSamples = [];
        root.trackOffsetFor = id;
        root.trackOffsetTouched = false;
        if (id === "") {
            root.trackOffsetLoaded = true;
            root.trackOffsetMs = 0;
            return;
        }
        const cached = root.trackOffsetCache[id];
        if (cached !== undefined) {
            root.trackOffsetLoaded = true;
            root.trackOffsetMs = cached;
            return;
        }
        root.trackOffsetLoaded = false;
        root.trackOffsetMs = 0;
        if (root.title !== "") {
            runStoreCmd(id, "offset-get" + offsetArgs(trackArtist(), root.title));
        } else {
            root.trackOffsetLoaded = true;
        }
    }

    // Per-song offset (on top of the default from the settings), saved for next time.
    function setTrackOffset(ms) {
        if (root.trackId === "") {
            return;
        }
        if (root.trackOffsetFor !== root.trackId) {
            loadTrackOffset();
        }
        const v = Math.max(-root.trackOffsetLimitMs, Math.min(root.trackOffsetLimitMs, Math.round(ms)));
        root.trackOffsetTouched = true;
        root.trackOffsetMs = v;
        const cache = root.trackOffsetCache;
        cache[root.trackId] = v;
        root.pendingOffsetSave = { trackId: root.trackId, artist: trackArtist(), title: root.title, ms: v };
        root.offsetChangeSerial += 1;
        offsetSaveTimer.restart();
    }

    function adjustOffset(deltaMs) {
        setTrackOffset(root.trackOffsetMs + deltaMs);
    }

    function resetTrackOffset() {
        root.tapSamples = [];
        setTrackOffset(0);
    }

    function flushOffsetSave() {
        const p = root.pendingOffsetSave;
        root.pendingOffsetSave = null;
        offsetSaveTimer.stop();
        if (p && p.title !== "") {
            runStoreCmd("", "offset-set" + offsetArgs(p.artist, p.title) + " --ms " + p.ms);
        }
    }

    property var pendingStoreCmds: ({}) // command -> trackId waiting for its saved offset

    function runStoreCmd(trackId, args) {
        const cmd = uniqueCmd("python3 " + shellQuote(storeScriptPath) + " " + args);
        root.pendingStoreCmds[cmd] = trackId;
        storeRunner.run(cmd);
    }

    function handleStoreResult(cmd, stdout) {
        const id = root.pendingStoreCmds[cmd];
        delete root.pendingStoreCmds[cmd];
        if (!id || id !== root.trackOffsetFor || root.trackOffsetLoaded) {
            return;
        }
        root.trackOffsetLoaded = true;
        let ms = 0;
        try {
            ms = Number(JSON.parse(stdout).ms) || 0;
        } catch (e) {
            console.warn("ilovelyrics: could not read the saved timing:", e);
        }
        if (!root.trackOffsetTouched) {
            root.trackOffsetCache[id] = ms;
            root.trackOffsetMs = ms;
        }
    }

    // Where the player is right now, from its clock (not the smoothed display clock).
    function livePlayerPosNs() {
        if (root.clockRunning) {
            return root.serverPosNs + (Date.now() - root.serverStampMs) * 1000000;
        }
        return root.audioPosNs + root.audioLagNs;
    }

    // What can be heard right now (behind the player while karaoke is on).
    function liveAudioPosNs() {
        return livePlayerPosNs() - root.audioLagNs;
    }

    // The line whose start is closest to what is on screen now (within 5 s), or -1.
    function nearestLineStart(shownNs) {
        const arr = root.lines;
        let best = -1;
        let bestDist = 5000000000;
        for (let i = 0; i < arr.length; i++) {
            if (!arr[i].text) {
                continue;
            }
            const dist = Math.abs(arr[i].timeNs - shownNs);
            if (dist < bestDist) {
                bestDist = dist;
                best = i;
            }
        }
        return best;
    }

    // Tap sync: called the moment the user hears a lyric line begin. Matches the tap to the
    // nearest line start and sets the offset that makes that line start exactly now. Several
    // taps are combined (median) so one sloppy tap does not throw the timing off.
    function tapSync() {
        if (root.trackId === "" || root.lines.length === 0) {
            return { ok: false, text: "" };
        }
        const audio = liveAudioPosNs();
        const idx = nearestLineStart(audio + root.offsetNs);
        if (idx < 0) {
            return { ok: false, text: "" };
        }
        const needMs = (root.lines[idx].timeNs - audio) / 1000000 - root.globalOffsetMs;
        const now = Date.now();
        const samples = root.tapSamples.filter(t => now - t.at < 45000);
        samples.push({ ms: needMs, at: now });
        while (samples.length > 5) {
            samples.shift();
        }
        root.tapSamples = samples;
        const sorted = samples.map(t => t.ms).sort((a, b) => a - b);
        const mid = sorted.length >> 1;
        const median = sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
        setTrackOffset(median);
        return { ok: true, text: root.lines[idx].text, count: samples.length };
    }

    function formatOffset(ms) {
        const v = Math.round(ms);
        return (v > 0 ? "+" : (v < 0 ? "\u2212" : "\u00b1")) + Math.abs(v) + " ms";
    }

    // ---- Lyrics of the song in the MPRIS player ---------------------------------------------

    // The lookup that is running or was last run
    property var fetch: ({ token: "", trackId: "", key: "", done: true, failures: 0 })
    property var skipSources: []     // sources the user turned down for this song (Retry)
    property int offlineRetries: 0

    function songKey(st) {
        return st.trackId + "|" + st.title + "|" + st.artists.join("|");
    }

    // Called for every change of the song. Short delay: players often send the new title, artist
    // and length one by one.
    function requestLyrics() {
        fetchTimer.restart();
    }

    function startFetch(force) {
        const st = root.mprisState;
        fetchTimer.stop();
        offlineTimer.stop();
        if (root.fetchSocket) {
            root.fetchSocket.sendTextMessage('{"type":"cancel"}');
            root.fetchSocket = null;
        }
        if (st.trackId === "" || st.title === "" || root.serverUrl === "") {
            root.fetch = { token: "", trackId: "", key: "", durMs: 0, done: true, failures: 0 };
            return;
        }
        const key = songKey(st);
        root.cmdSeq += 1;
        root.fetch = {
            token: String(root.cmdSeq),
            trackId: st.trackId,
            key: key,
            durMs: Math.round(st.lengthNs / 1000000),
            done: false,
            failures: root.fetch.key === key ? root.fetch.failures : 0
        };
        if (st.lines.length === 0) {
            st.lyricState = "getting";
        }
        fetchRunner.run("python3 " + shellQuote(fetchScriptPath) + " get"
            + " --ws=" + shellQuote(root.serverUrl)
            + " --token=" + root.fetch.token
            + " --track-id=" + shellQuote(st.trackId)
            + " --title=" + shellQuote(st.title)
            + " --artist=" + shellQuote(st.artist)
            + " --artists=" + shellQuote(JSON.stringify(st.artists))
            + " --album=" + shellQuote(st.album)
            + " --url=" + shellQuote(st.url)
            + " --duration-ms=" + root.fetch.durMs
            + " --dir=" + shellQuote(root.effectiveSaveDir)
            + (st.text !== "" ? " --text=" + shellQuote(st.text) : "")
            + (force ? " --force" : "")
            + (root.skipSources.length > 0 ? " --skip=" + shellQuote(root.skipSources.join(",")) : "")
            + " #" + root.fetch.token);
    }

    function handleLyrics(msg) {
        const st = root.mprisState;
        if (String(msg.token) !== root.fetch.token || st.trackId !== root.fetch.trackId) {
            return;
        }
        if (msg.status === "found") {
            setStateLines(st, msg.lines);
            st.lyricState = "found";
            st.fromStore = msg.origin === "store" || msg.origin === "file";
            st.provider = String(msg.provider || "");
            if (msg.final && root.skipSources.indexOf(st.provider) >= 0) {
                root.skipSources = []; // been through all of them: start over next time
            }
            if (msg.offsetMs !== undefined) {
                takeOffset(st.trackId, Number(msg.offsetMs));
            }
        } else if (st.lines.length === 0) {
            st.lyricState = msg.status === "offline" ? "offline" : "missing";
        }
        if (msg.final) {
            root.fetch.done = true;
            root.fetch.failures = 0;
            root.retrying = false;
            if (msg.status === "offline") {
                root.offline = true;
                retryWhenOnline();
            } else if (msg.status !== "found" || !st.fromStore) {
                root.offline = false;
                root.offlineRetries = 0;
            }
        }
        if (root.activeSource === "mpris") {
            applyActiveState();
        }
    }

    // The fetcher matched an earlier manual correction to the new timing of replaced lyrics.
    function takeOffset(trackId, ms) {
        root.trackOffsetCache[trackId] = ms;
        if (root.trackOffsetFor === trackId && !root.trackOffsetTouched) {
            root.trackOffsetLoaded = true;
            root.trackOffsetMs = ms;
        }
    }

    function retryWhenOnline() {
        offlineTimer.interval = Math.min(60000, 5000 * Math.pow(2, root.offlineRetries));
        root.offlineRetries += 1;
        offlineTimer.restart();
    }

    function fetcherExited(cmd) {
        if (root.fetch.done || !cmd.endsWith(" #" + root.fetch.token)) {
            return;
        }
        // It went away without an answer. (Its last message is always delivered first, or within
        // the short wait below.)
        fetchCrashTimer.token = root.fetch.token;
        fetchCrashTimer.restart();
    }

    function fetcherCrashed(token) {
        if (root.fetch.done || root.fetch.token !== token) {
            return;
        }
        root.fetch.failures += 1;
        if (root.fetch.failures < 3) {
            startFetch(false);
        } else {
            handleLyrics({ token: token, status: "missing", final: true });
        }
    }

    // "Retry sync": look again, at another source than the one the shown lyrics came from.
    function retrySync() {
        root.offline = false;
        root.retrying = true;
        if (root.activeSource === "spotify") {
            if (!sendSpotifyCmd("retry", 0)) {
                root.retrying = false;
            }
            return;
        }
        const st = root.mprisState;
        if (st.trackId === "") {
            root.retrying = false;
            return;
        }
        // Showing the saved copy: fetch it fresh from every source and overwrite the save. Showing
        // a fresh answer already: that source was turned down, try the next one.
        if (st.lines.length > 0 && !st.fromStore && st.provider !== "" && root.skipSources.indexOf(st.provider) < 0) {
            root.skipSources = root.skipSources.concat([st.provider]);
        }
        startFetch(true);
        applyActiveState();
    }

    // ---- Messages from the helpers ----------------------------------------------------------

    function updateSourceState(st, msg) {
        const id = String(msg.id || "");
        const info = msg.info || {};
        st.authNeeded = Boolean(msg.authNeeded);
        if (id === "") {
            Object.assign(st, makeEmptyState(), { authNeeded: st.authNeeded });
            return;
        }
        if (id !== st.trackId) {
            clearStateLyrics(st);
        }
        const artists = Array.isArray(info.artists) ? info.artists.map(a => String(a)) : [];
        const status = String(info.status || "Stopped");
        if (status !== st.status) {
            st.statusSinceMs = Date.now();
        }
        st.trackId = id;
        st.player = String(msg.player || info.player || "");
        st.title = String(info.title || "");
        st.artist = String(info.artist || "");
        st.artists = artists;
        st.artistsDisplay = artists.length > 0 ? artists.join(", ") : st.artist;
        st.album = String(info.album || "");
        st.coverUrl = String(info.cover || "");
        st.url = String(info.url || "");
        st.text = String(info.text || "");
        st.status = status;
        st.lengthNs = Number(info.length || 0);
        st.serverPosNs = Number(info.position || 0);
        st.serverStampMs = Date.now();
    }

    function handleMprisTick(msg) {
        const st = root.mprisState;
        const before = songKey(st);
        updateSourceState(st, msg);
        if (songKey(st) !== before) {
            root.skipSources = [];
            root.offlineRetries = 0;
            root.retrying = false;
            requestLyrics();
        } else if (Math.abs(st.lengthNs / 1000000 - root.fetch.durMs) > 5000 && root.fetch.trackId === st.trackId
                   && st.lyricState !== "found") {
            requestLyrics(); // some browsers know the length a little later; it helps to find the song
        }
        if (st.trackId !== "" && st.lyricState === "") {
            st.lyricState = "getting";
        }
        applyActiveState();
    }

    function handleSpotifyTick(msg) {
        const st = root.spotifyState;
        updateSourceState(st, msg);
        if (st.trackId !== "") {
            if (Array.isArray(msg.lines)) {
                setStateLines(st, msg.lines);
            }
            st.lyricState = st.lines.length > 0 ? "found"
                : (msg.offline ? "offline" : (msg.alt === "getting" ? "getting" : "missing"));
            st.fromStore = Boolean(msg.fromStore);
            st.provider = String(msg.provider || "");
            if (msg.offsetMs !== undefined) {
                takeOffset(st.trackId, Number(msg.offsetMs));
            }
            if (root.activeSource === "spotify") {
                root.offline = Boolean(msg.offline);
                root.retrying = Boolean(msg.busy);
            }
        }
        applyActiveState();
    }

    function chooseActiveSource() {
        const sp = root.spotifyState;
        const mp = root.mprisState;
        if (!root.spotifyWanted || sp.authNeeded || sp.trackId === "") {
            return "mpris";
        }
        const local = mp.trackId !== "" && isSpotifyMprisPlayer(mp.player);
        // Spotify on this machine: its MPRIS interface is faster and more exact than the Web API,
        // which also needs a few seconds to notice a pause.
        if (local && (mp.status === "Playing" || Date.now() - mp.statusSinceMs < 5000)) {
            return "mpris";
        }
        if (sp.status === "Playing") {
            return "spotify";
        }
        if (mp.trackId === "") {
            return "spotify";
        }
        return mp.status === "Playing" ? "mpris" : root.lastActiveSource;
    }

    function applyActiveState() {
        const source = chooseActiveSource();
        const sourceChanged = source !== root.activeSource;
        const st = source === "spotify" ? root.spotifyState : root.mprisState;
        if (sourceChanged) {
            root.activeSource = source;
            root.statusHoldValue = "";
        }

        // Play/Pause: show what was asked for until the player confirms it, or until
        // statusHoldTimer or a failed command says that it will not happen.
        if (root.statusHoldValue === st.status || st.trackId !== root.trackId) {
            root.statusHoldValue = "";
        }
        if (st.status === "Playing") {
            root.lastActiveSource = source;
        }
        const trackChanged = sourceChanged || st.trackId !== root.trackId;

        root.spotifyAuthNeeded = root.spotifyWanted && root.spotifyState.authNeeded;
        root.sourceStatus = st.status;
        root.status = root.statusHoldValue !== "" ? root.statusHoldValue : st.status;
        root.title = st.title;
        root.artist = st.artist;
        root.artistsDisplay = st.artistsDisplay;
        root.album = st.album;
        root.coverUrl = st.coverUrl;
        root.lengthNs = st.lengthNs;
        root.trackId = st.trackId;

        root.hasWordSync = st.hasWordSync;
        root.fromStore = st.fromStore;
        root.lyricState = st.lyricState;
        root.provider = st.provider;
        if (root.lines !== st.lines) {
            root.activeLineIndex = -1; // never point into the old lines
            root.lines = st.lines;
        }

        // A pause that is not confirmed yet keeps the lyrics where they stopped.
        if (!(root.statusHoldValue === "Paused" && st.status === "Playing")) {
            root.serverPosNs = st.serverPosNs;
            root.serverStampMs = st.serverStampMs;
            const target = expectedPosNs();
            if (trackChanged || !root.clockRunning || Math.abs(root.displayPosNs - target) > 400000000) {
                root.displayPosNs = target;
            }
        }
        root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
        tellSpotifyStandby();
    }

    // Where the lyric clock should be now, according to the source.
    function expectedPosNs() {
        const run = root.clockRunning ? (Date.now() - root.serverStampMs) * 1000000 : 0;
        const pos = root.serverPosNs + run + root.clockShiftNs;
        return root.lengthNs > 0 ? Math.min(root.lengthNs + Math.max(0, root.clockShiftNs), pos) : pos;
    }

    function handleMessage(webSocket, msg) {
        switch (msg.type) {
        case "pid":
            replaceSocket(root.mprisSocket, webSocket);
            root.mprisSocket = webSocket;
            root.bridgePid = Math.floor(Number(msg.pid)) || 0;
            root.bridgeFailures = 0;
            root.helperBroken = false;
            break;
        case "tick":
            handleMprisTick(msg);
            break;
        case "hello":
            replaceSocket(root.spotifySocket, webSocket);
            root.spotifySocket = webSocket;
            root.spotifyPid = Math.floor(Number(msg.pid)) || 0;
            root.spotifyFailures = 0;
            root.spotifyStandby = false;
            break;
        case "spotify_tick":
            handleSpotifyTick(msg);
            break;
        case "cmd_result":
            handleCmdResult(msg);
            break;
        case "fetch_hello":
            if (String(msg.token) === root.fetch.token) {
                root.fetchSocket = webSocket;
            } else {
                webSocket.sendTextMessage('{"type":"cancel"}');
            }
            break;
        case "lyrics":
            handleLyrics(msg);
            break;
        case "karaoke_hello":
            if (!root.karaokeWanted || root.karaokeCmd === "") {
                webSocket.active = false; // turned off while it was starting: it cleans up and exits
                break;
            }
            replaceSocket(root.karaokeSocket, webSocket);
            root.karaokeSocket = webSocket;
            root.karaokePid = Math.floor(Number(msg.pid)) || 0;
            root.karaokeUsedFallback = Boolean(msg.fallback);
            break;
        case "karaoke":
            if (webSocket === root.karaokeSocket) {
                handleKaraoke(msg);
            }
            break;
        case "stem_energy":
            if (webSocket === root.karaokeSocket) {
                root.enqueueStemEnergy(msg);
            }
            break;
        case "pitch_frames":
            if (webSocket === root.karaokeSocket) {
                root.enqueuePitchFrames(msg);
            }
            break;
        }
        root.connected = root.mprisSocket !== null || root.spotifySocket !== null;
    }

    function replaceSocket(oldSocket, newSocket) {
        if (oldSocket && oldSocket !== newSocket) {
            oldSocket.active = false;
        }
    }

    function socketClosed(webSocket) {
        if (root.fetchSocket === webSocket) {
            root.fetchSocket = null;
        }
        if (root.karaokeSocket === webSocket) {
            root.karaokeSocket = null;
            finishKaraokeStop();
        }
        if (root.mprisSocket === webSocket) {
            root.mprisSocket = null;
        }
        if (root.spotifySocket === webSocket) {
            root.spotifySocket = null;
            root.spotifyState = makeEmptyState();
            if (!root.stopping) {
                applyActiveState();
            }
        }
        root.connected = root.mprisSocket !== null || root.spotifySocket !== null;
    }

    // ---- Helper processes -------------------------------------------------------------------

    // The executable engine treats an identical command as the same (still running) job.
    function uniqueCmd(cmd) {
        root.cmdSeq += 1;
        return cmd + " #" + root.cmdSeq;
    }

    function killHelper(pid) {
        if (pid > 1) {
            controlRunner.run(uniqueCmd("kill -TERM " + pid + " 2>/dev/null"));
        }
    }

    function startBridge() {
        stopBridge();
        if (root.serverUrl === "") {
            return;
        }
        root.bridgeCmd = uniqueCmd(shellQuote(bridgePath) + " " + shellQuote(root.serverUrl)
            + " " + shellQuote(root.players));
        bridgeRunner.run(root.bridgeCmd);
    }

    function stopBridge() {
        root.bridgeCmd = ""; // its exit is expected now
        if (root.mprisSocket) {
            root.mprisSocket.active = false;
            root.mprisSocket = null;
        }
        killHelper(root.bridgePid);
        root.bridgePid = 0;
    }

    function startSpotify() {
        stopSpotify();
        if (root.serverUrl === "" || !root.spotifyWanted) {
            root.spotifyState = makeEmptyState();
            applyActiveState();
            return;
        }
        root.spotifyCmd = uniqueCmd("python3 " + shellQuote(spotifyScriptPath)
            + " " + shellQuote(root.serverUrl)
            + " " + shellQuote(root.spotifyClientId.trim())
            + " " + shellQuote(root.spotifyClientSecret.trim())
            + " " + shellQuote(root.effectiveSaveDir));
        spotifyRunner.run(root.spotifyCmd);
    }

    function stopSpotify() {
        root.spotifyCmd = "";
        if (root.spotifySocket) {
            root.spotifySocket.active = false;
            root.spotifySocket = null;
        }
        killHelper(root.spotifyPid);
        root.spotifyPid = 0;
    }

    function restartLater(timer, delayMs) {
        timer.interval = delayMs;
        timer.restart();
    }

    onPlayersChanged: restartLater(bridgeTimer, 150)
    onServerUrlChanged: {
        restartLater(bridgeTimer, 20);
        restartLater(spotifyTimer, 40);
        if (root.karaokeWanted) {
            restartLater(karaokeTimer, 60);
        }
    }
    onSpotifyEnabledChanged: restartLater(spotifyTimer, 200)
    onSpotifyClientIdChanged: restartLater(spotifyTimer, 200)
    onSpotifyClientSecretChanged: restartLater(spotifyTimer, 200)
    onEffectiveSaveDirChanged: {
        if (root.spotifyWanted) {
            restartLater(spotifyTimer, 200);
        }
        if (root.mprisState.trackId !== "") {
            requestLyrics();
        }
    }

    Component.onDestruction: {
        stopping = true;
        flushOffsetSave();
        stopBridge();
        stopSpotify();
        stopKaraoke(true);
    }

    onKaraokeWantedChanged: {
        if (karaokeWanted) {
            karaokeRechecks = 0;
        }
        restartLater(karaokeTimer, 50);
    }
    onKaraokePythonChanged: if (karaokeWanted) restartLater(karaokeTimer, 300)
    onKaraokeEngineChanged: if (karaokeWanted) restartLater(karaokeTimer, 300)

    // PipeWire stream-name hint for the daemon's --match, from the active player.
    function karaokeMatchArgs() {
        const p = String((root.mprisState && root.mprisState.player) || "").toLowerCase();
        const table = [["spotifast", "spotify"], ["spotify", "spotify"], ["brave", "brave"],
                       ["chrom", "chromium"], ["firefox", "firefox"], ["mpv", "mpv"],
                       ["vlc", "vlc"], ["youtube", "youtube"]];
        for (let i = 0; i < table.length; i++) {
            if (p.indexOf(table[i][0]) >= 0) {
                return " --match " + shellQuote(table[i][1]);
            }
        }
        return "";
    }

    function startKaraoke() {
        if (karaokeStopTimer.running) {
            return; // previous daemon is fading out; finishKaraokeStop() will relaunch
        }
        if (root.karaokeSocket || root.karaokePid > 0) {
            stopKaraoke(false);
            if (karaokeStopTimer.running) {
                return;
            }
        }
        if (!root.karaokeWanted || root.serverUrl === "") {
            return;
        }
        // Use the configured Python when it exists. A configured path on a drive that is
        // not mounted (or was removed) falls back to python3, which can still run the
        // center engine instead of failing with "Python not found".
        const py = root.karaokePython.trim();
        const args = " " + shellQuote(karaokeScriptPath) + " " + shellQuote(root.serverUrl)
            + " --engine " + shellQuote(root.karaokeEngine)
            // The 6-stem model passes slower (~285 ms); 500 ms blocks keep it realtime.
            + (root.karaokeEngine === "demucs6" ? " --block-ms 500" : "")
            // Follow the active player's PipeWire stream (YouTube in a browser, mpv, ...),
            // not just Spotify-named streams.
            + (root.karaokeMatchArgs());
        const launch = py === "" ? "python3" + args
            : "if [ -x " + shellQuote(py) + " ]; then " + shellQuote(py) + args
              + "; else python3" + args + " --fallback; fi";
        root.karaokeState = "loading";
        root.karaokeMessage = "";
        root.karaokeUsedFallback = false;
        root.karaokeProbeCmd = "";
        root.karaokeCmd = uniqueCmd(launch);
        karaokeRunner.run(root.karaokeCmd);
    }

    function stopKaraoke(immediate) {
        root.karaokeCmd = "";
        // Ask a running daemon to crossfade out and restore routing before exiting;
        // karaokeStopTimer falls back to SIGTERM if it does not finish promptly.
        if (!immediate && root.karaokeState === "running"
            && root.karaokeSocket && root.karaokeSocket.status === WebSocket.Open) {
            root.karaokeSocket.sendTextMessage(JSON.stringify({ type: "stop" }));
            karaokeStopTimer.restart();
            return;
        }
        forceStopKaraoke();
    }

    function forceStopKaraoke() {
        karaokeStopTimer.stop();
        if (root.karaokeSocket) {
            const sock = root.karaokeSocket;
            root.karaokeSocket = null;
            sock.active = false; // it undoes its routing when the widget hangs up
        }
        killHelper(root.karaokePid);
        root.karaokePid = 0;
        root.karaokeState = "off";
        root.karaokeEngineName = "";
        root.karaokeUsedFallback = false;
        root.karaokeProbeCmd = "";
        root.clearStemEnergy();
    }

    function finishKaraokeStop() {
        const wasStopping = karaokeStopTimer.running;
        karaokeStopTimer.stop();
        if (root.karaokeSocket) {
            const sock = root.karaokeSocket;
            root.karaokeSocket = null;
            sock.active = false;
        }
        root.karaokePid = 0;
        root.karaokeEngineName = "";
        root.karaokeUsedFallback = false;
        root.karaokeProbeCmd = "";
        root.clearStemEnergy();
        if (root.karaokeState !== "error") {
            root.karaokeState = "off";
        }
        if (wasStopping && root.karaokeWanted && !root.stopping) {
            startKaraoke();
        }
    }

    function enqueueStemEnergy(msg) {
        const q = root._stemEnergyQueue;
        q.push({
            t: Date.now(),
            vocals: Math.max(0, Number(msg.vocals) || 0),
            drums: Math.max(0, Number(msg.drums) || 0),
            bass: Math.max(0, Number(msg.bass) || 0),
            other: Math.max(0, Number(msg.other) || 0),
            guitar: Math.max(0, Number(msg.guitar) || 0),
            piano: Math.max(0, Number(msg.piano) || 0)
        });
        // Safety cap (10 Hz * 12 s) in case samples arrive while timer is stopped.
        if (q.length > 120) {
            q.splice(0, q.length - 120);
        }
    }

    function flushStemEnergyQueue(nowMs) {
        const q = root._stemEnergyQueue;
        if (!q || q.length === 0) {
            return false;
        }
        const now = nowMs !== undefined ? nowMs : Date.now();
        // Writer-synced telemetry is only ~OUT_MS (70 ms) ahead of the speakers now,
        // unlike the old engine-side levels that were a full pipeline delay early.
        const delay = 70;
        let latest = null;
        while (q.length > 0 && now - q[0].t >= delay) {
            latest = q.shift();
        }
        if (latest !== null) {
            root.stemEnergy = {
                "vocals": latest.vocals, "drums": latest.drums,
                "bass": latest.bass, "other": latest.other,
                "guitar": latest.guitar || 0, "piano": latest.piano || 0
            };
            return true;
        }
        return false;
    }

    function clearStemEnergy() {
        root._stemEnergyQueue.length = 0;
        root._pitchQueue.length = 0;
        root.pitchPoints = [];
        root.stemEnergy = { "vocals": 0, "drums": 0, "bass": 0, "other": 0, "guitar": 0, "piano": 0 };
    }

    function enqueuePitchFrames(msg) {
        if (!msg.frames || !msg.frames.length) {
            return;
        }
        const base = Date.now() + (root.karaokeDelayMs > 0 ? root.karaokeDelayMs : 800);
        const q = root._pitchQueue;
        for (let i = 0; i < msg.frames.length; i++) {
            const f = msg.frames[i];
            if (!f || f.length < 4) {
                continue;
            }
            q.push({
                at: base + (Number(f[0]) || 0),
                midi: Number(f[1]) || 0,
                conf: Math.max(0, Math.min(1, Number(f[2]) || 0)),
                rms: Math.max(0, Number(f[3]) || 0)
            });
        }
        if (q.length > 600) {
            q.splice(0, q.length - 600);
        }
    }

    function flushPitchQueue(nowMs) {
        const q = root._pitchQueue;
        if (!q || q.length === 0) {
            if (root.pitchPoints.length > 0) {
                root.pitchPoints = [];
            }
            return false;
        }
        const now = nowMs !== undefined ? nowMs : Date.now();
        while (q.length > 0 && q[0].at < now - 1500) {
            q.shift();
        }
        const win = [];
        for (let i = 0; i < q.length; i++) {
            if (q[i].at <= now + 1200) {
                win.push(q[i]);
            }
        }
        root.pitchPoints = win;
        return win.length > 0;
    }

    function sendStemGains() {
        if (root.karaokeSocket && root.karaokeSocket.status === WebSocket.Open) {
            root.karaokeSocket.sendTextMessage(JSON.stringify({ type: "stems", gains: root.stemGains }));
        }
    }

    function setStemGain(name, value) {
        const g = Object.assign({}, root.stemGains);
        g[name] = Math.max(0, Math.min(2, Number(value) || 0));
        root.stemGains = g;
        root.sendStemGains();
    }

    function setStemPreset(preset) {
        const names = root.stemSources && root.stemSources.length > 0 ? root.stemSources
            : ["vocals", "drums", "bass", "other", "guitar", "piano"];
        const keep = { "full": null, "karaoke": "not-vocals", "acapella": "vocals",
                       "drums": "drums", "bass": "bass", "piano": "piano", "guitar": "guitar" }[preset];
        if (keep === undefined) {
            return;
        }
        const g = {};
        for (let i = 0; i < names.length; i++) {
            g[names[i]] = (keep === null || keep === "not-vocals") ? (keep === "not-vocals" && names[i] === "vocals" ? 0 : 1)
                : (names[i] === keep ? 1 : 0);
        }
        root.stemGains = g;
        root.sendStemGains();
    }

    function toggleStem(name) {
        root.setStemGain(name, root.stemGains[name] > 0 ? 0 : 1);
    }

    function handleKaraoke(msg) {
        const state = String(msg.state || "");
        if (msg.fallback !== undefined) {
            root.karaokeUsedFallback = Boolean(msg.fallback);
        }
        if (msg.sources !== undefined) {
            root.stemSources = msg.sources || [];
        }
        if (msg.engine && state !== "loading") {
            root.karaokeEngineName = String(msg.engine);
            if (root.karaokeEngineName.indexOf("demucs") === 0) {
                root.karaokeRechecks = 0;
            } else {
                root.clearStemEnergy();
            }
        }
        if (state === "running") {
            if (root.karaokeState !== "running") {
                root.sendStemGains(); // a fresh daemon starts from karaoke defaults
            }
            // The measured delay wobbles by a few ms; only follow real changes.
            const ms = Math.round(Number(msg.delayMs) || 0);
            if (root.karaokeState !== "running" || Math.abs(ms - root.karaokeDelayMs) >= 15) {
                root.karaokeDelayMs = ms;
            }
        }
        if (state === "error") {
            root.karaokeMessage = String(msg.message || "");
            root.clearStemEnergy();
        }
        if (state === "stopped") {
            finishKaraokeStop();
            return;
        }
        root.karaokeState = state;
    }

    // ---- Transport --------------------------------------------------------------------------

    property string lastSeq: ""
    property int lastSeekMs: 0
    property bool spotifyStandby: false

    function sendSpotifyCmd(action, posMs) {
        if (!root.spotifySocket || root.spotifySocket.status !== WebSocket.Open) {
            return false;
        }
        root.spotifySocket.sendTextMessage(JSON.stringify({ type: "cmd", action: action, posMs: posMs || 0 }));
        return true;
    }

    // While a Spotify client on this machine is followed, the Web API only needs a glance.
    function tellSpotifyStandby() {
        const mp = root.mprisState;
        const standby = root.activeSource === "mpris" && mp.status === "Playing" && isSpotifyMprisPlayer(mp.player);
        if (root.spotifySocket && standby !== root.spotifyStandby) {
            root.spotifyStandby = standby;
            sendSpotifyCmd(standby ? "standby" : "active", 0);
        }
    }

    function sendPlayerCmd(action, posMs) {
        const player = root.mprisState.player;
        if (!root.mprisSocket || root.mprisSocket.status !== WebSocket.Open || player === "") {
            return false;
        }
        root.cmdSeq += 1;
        root.lastSeq = String(root.cmdSeq);
        root.mprisSocket.sendTextMessage(JSON.stringify({
            cmd: action, player: player, posMs: Math.max(0, Math.round(posMs || 0)), seq: root.lastSeq
        }));
        return true;
    }

    // action: "play" | "pause" | "next" | "previous" | "seek"
    function transport(action, posMs) {
        if (root.activeSource !== "spotify") {
            return sendPlayerCmd(action, posMs);
        }
        root.lastSeekMs = Math.round(posMs || 0);
        // Spotify (or Spotifast) playing this very song here: tell it directly, like its own
        // buttons. Going through the Web API makes the round trip to Spotify and back, and the
        // player restarts the next song from scratch (a short stop before it plays).
        if (localPlaysSpotifyTrack() && sendPlayerCmd(action, posMs)) {
            return true;
        }
        return sendSpotifyCmd(action, posMs) || (localSpotify() && sendPlayerCmd(action, posMs));
    }

    function localSpotify() {
        return root.mprisState.trackId !== "" && isSpotifyMprisPlayer(root.mprisState.player);
    }

    function localPlaysSpotifyTrack() {
        const a = root.mprisState, b = root.spotifyState;
        return localSpotify() && a.title !== "" && a.title.toLowerCase() === String(b.title || "").toLowerCase();
    }

    function handleCmdResult(msg) {
        if (msg.ok) {
            return;
        }
        if (msg.source === "spotify") {
            // The Web API refuses some devices (403). If Spotify runs here, ask it directly.
            if (localSpotify() && sendPlayerCmd(String(msg.action), root.lastSeekMs)) {
                return;
            }
        } else if (String(msg.seq) !== root.lastSeq) {
            return; // about an earlier click
        }
        dropStatusHold();
    }

    function dropStatusHold() {
        statusHoldTimer.stop();
        root.statusHoldValue = "";
        applyActiveState();
    }

    // Always says which of the two it wants, and tells the player that is shown. A "toggle" turns
    // the wrong way round whenever the widget and the player disagree.
    function playPause() {
        if (!root.hasTrack) {
            return;
        }
        const pause = root.isPlaying;
        if (pause && root.clockRunning) {
            root.serverPosNs = livePlayerPosNs(); // stop right here
            root.serverStampMs = Date.now();
        }
        if (transport(pause ? "pause" : "play", 0)) {
            root.statusHoldValue = pause ? "Paused" : "Playing";
            root.status = root.statusHoldValue;
            statusHoldTimer.restart();
        }
    }

    function nextTrack() {
        transport("next", 0);
    }

    function previousTrack() {
        transport("previous", 0);
    }

    function seekToNs(posNs) {
        const st = root.activeSource === "spotify" ? root.spotifyState : root.mprisState;
        if (!transport("seek", Math.round(posNs / 1000000))) {
            return;
        }
        // Move the visible clock immediately; the player catches up on its next update.
        st.serverPosNs = posNs;
        st.serverStampMs = Date.now();
        root.serverPosNs = posNs;
        root.serverStampMs = st.serverStampMs;
        root.displayPosNs = posNs + root.clockShiftNs;
        root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
    }

    function seekToSeconds(sec) {
        seekToNs(Math.max(0, sec * 1000000000));
    }

    function seekToLine(lineIndex) {
        if (lineIndex >= 0 && lineIndex < root.lines.length) {
            // The line is sung at (lyric time - offset) in the audio.
            seekToNs(Math.max(0, root.lines[lineIndex].timeNs - root.offsetNs));
        }
    }

    // ---- Lyric clock ------------------------------------------------------------------------

    // Nothing to follow word by word: a few updates a second keep the seek bar going.
    readonly property bool clockSmooth: clockRunning && animationNeeded && lines.length > 0
    // Frames only drive the clock on screens that are not (much) faster than maxFps. A running
    // FrameAnimation makes every window of the process render at the full refresh rate.
    property bool screenIsFaster: false
    property double lastStepMs: 0

    onMaxFpsChanged: screenIsFaster = false
    onClockSmoothChanged: lastStepMs = Date.now()

    function stepClock() {
        const now = Date.now();
        const dt = Math.max(0, Math.min(250, now - root.lastStepMs));
        root.lastStepMs = now;
        const expected = expectedPosNs();
        let next = root.displayPosNs + dt * 1000000;
        const err = expected - next;
        if (Math.abs(err) > 400000000) {
            next = expected;
        } else {
            next += err * Math.min(1, dt * 0.003);
        }
        root.displayPosNs = next;
        const idx = computeActiveLineIndex(next);
        if (idx !== root.activeLineIndex) {
            root.activeLineIndex = idx;
        }
    }

    FrameAnimation {
        id: frameClock
        running: root.clockSmooth && !root.screenIsFaster
        onTriggered: {
            root.stepClock();
            if (root.maxFps > 0 && currentFrame > 40 && smoothFrameTime > 0
                && 1 / smoothFrameTime > root.maxFps * 1.2) {
                root.screenIsFaster = true;
            }
        }
    }

    Timer {
        running: root.clockSmooth && root.screenIsFaster
        interval: Math.max(1, Math.floor(1000 / Math.max(1, root.maxFps)))
        repeat: true
        onTriggered: root.stepClock()
    }

    Timer {
        running: root.clockRunning && root.animationNeeded && !root.clockSmooth
        interval: 250
        repeat: true
        onTriggered: root.displayPosNs = root.expectedPosNs()
    }

    // Views come back with the clock where it should be.
    onAnimationNeededChanged: {
        if (animationNeeded && clockRunning) {
            displayPosNs = expectedPosNs();
            activeLineIndex = computeActiveLineIndex(displayPosNs);
        }
    }

    // ---- Timers and processes ---------------------------------------------------------------

    Timer {
        id: bridgeTimer
        onTriggered: root.startBridge()
    }

    Timer {
        id: spotifyTimer
        onTriggered: root.startSpotify()
    }

    Timer {
        id: statusHoldTimer
        interval: 4000
        onTriggered: root.dropStatusHold()
    }

    Timer {
        id: fetchTimer
        interval: 120
        onTriggered: root.startFetch(false)
    }

    Timer {
        id: fetchCrashTimer
        property string token: ""
        interval: 600
        onTriggered: root.fetcherCrashed(token)
    }

    Timer {
        id: offlineTimer
        onTriggered: root.startFetch(false)
    }

    Timer {
        id: offsetSaveTimer
        interval: 700
        onTriggered: root.flushOffsetSave()
    }

    RunCommand {
        id: bridgeRunner
        onExited: function(cmd) {
            if (root.stopping || cmd !== root.bridgeCmd) {
                return; // we stopped it ourselves
            }
            root.bridgePid = 0;
            root.bridgeFailures += 1;
            root.helperBroken = root.bridgeFailures >= 3;
            root.restartLater(bridgeTimer, Math.min(30000, 1000 * Math.pow(2, root.bridgeFailures - 1)));
        }
    }

    RunCommand {
        id: spotifyRunner
        onExited: function(cmd) {
            if (root.stopping || cmd !== root.spotifyCmd) {
                return;
            }
            root.spotifyPid = 0;
            root.spotifyFailures += 1;
            root.restartLater(spotifyTimer, Math.min(60000, 2000 * Math.pow(2, root.spotifyFailures - 1)));
        }
    }

    RunCommand {
        id: fetchRunner
        onExited: function(cmd) {
            root.fetcherExited(cmd);
        }
    }

    RunCommand {
        id: storeRunner
        onExited: function(cmd, exitCode, exitStatus, stdout) {
            root.handleStoreResult(cmd, stdout);
        }
    }

    // ---- Guitar chords ----------------------------------------------------------------------
    property string chordsText: ""
    property var chordsVersions: []
    property int chordsVersionIndex: -1
    property string chordsTitle: ""
    property string chordsVersionLabel: ""
    property int chordsCapo: 0
    property bool chordsLoading: false
    property string chordsError: ""
    property int chordsKey: 0
    property string chordsTrackKey: ""
    property string _chordsSearchCmd: ""
    property string _chordsFetchCmd: ""
    property string _chordsPendingKey: ""
    readonly property int _chordsMaxChars: 65536
    readonly property string displayChordsText: chordsKey === 0
        ? chordsText
        : transposeChordsJs(chordsText, chordsKey)

    function currentChordsKey() {
        return root.trackId + "|" + root.title + "|" + trackArtist();
    }

    function hasChordsForCurrent() {
        const key = currentChordsKey();
        return root.trackId !== "" && root.chordsTrackKey === key
            && (root.chordsText !== "" || root.chordsVersions.length > 0);
    }

    function clearChords() {
        root._chordsSearchCmd = "";
        root._chordsFetchCmd = "";
        root._chordsPendingKey = "";
        root.chordsText = "";
        root.chordsVersions = [];
        root.chordsVersionIndex = -1;
        root.chordsTitle = "";
        root.chordsVersionLabel = "";
        root.chordsCapo = 0;
        root.chordsLoading = false;
        root.chordsError = "";
        root.chordsKey = 0;
        root.chordsTrackKey = "";
    }

    function transposeChordsJs(text, semitones) {
        if (!text) {
            return "";
        }
        const shift = ((Math.round(Number(semitones) || 0) % 12) + 12) % 12;
        if (shift === 0) {
            return text;
        }
        const notes = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
        const toSemi = {
            "C": 0, "B#": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3,
            "E": 4, "Fb": 4, "F": 5, "E#": 5, "F#": 6, "Gb": 6,
            "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11, "Cb": 11
        };
        const coreRe = /^([A-G])([#b]?)((?:maj|min|dim|aug|sus|add|m|M|[0-9]+|[#b][0-9]+|\([^)]*\))*)(?:\/([A-G])([#b]?))?$/;
        return text.replace(/\[([^\[\]\n]{1,24})\]/g, function(full, token) {
            const m = coreRe.exec(token);
            if (!m) {
                return full;
            }
            const rIdx = toSemi[m[1] + (m[2] || "")];
            if (rIdx === undefined) {
                return full;
            }
            const newRoot = notes[(rIdx + shift) % 12];
            const qual = m[3] || "";
            if (m[4]) {
                const bIdx = toSemi[m[4] + (m[5] || "")];
                const newBass = bIdx !== undefined ? notes[(bIdx + shift) % 12] : (m[4] + (m[5] || ""));
                return "[" + newRoot + qual + "/" + newBass + "]";
            }
            return "[" + newRoot + qual + "]";
        });
    }

    function transposeChords(delta) {
        if (delta === 0) {
            root.chordsKey = 0;
            return;
        }
        let next = root.chordsKey + Math.round(Number(delta) || 0);
        while (next > 11) {
            next -= 12;
        }
        while (next < -11) {
            next += 12;
        }
        root.chordsKey = next;
    }

    function fetchChordsForCurrent(force) {
        const t = root.title.trim();
        if (t === "") {
            root.chordsLoading = false;
            root.chordsError = i18n("No track playing");
            return;
        }
        if (!force && hasChordsForCurrent()) {
            return;
        }
        const key = currentChordsKey();
        root._chordsPendingKey = key;
        root.chordsTrackKey = key;
        root.chordsLoading = true;
        root.chordsError = "";
        root.chordsText = "";
        root.chordsVersions = [];
        root.chordsVersionIndex = -1;
        root.chordsTitle = t;
        root.chordsVersionLabel = "";
        root.chordsCapo = 0;
        root.chordsKey = 0;
        root._chordsFetchCmd = "";
        const cmd = uniqueCmd("python3 " + shellQuote(chordsScriptPath) + " search"
            + " --title " + shellQuote(t)
            + " --artist " + shellQuote(trackArtist())
            + (force ? " --no-cache" : ""));
        root._chordsSearchCmd = cmd;
        chordsRunner.run(cmd);
    }

    function selectChordsVersion(index) {
        const idx = Number(index);
        if (!Array.isArray(root.chordsVersions) || idx < 0 || idx >= root.chordsVersions.length) {
            return;
        }
        const v = root.chordsVersions[idx];
        if (!v || !v.url) {
            return;
        }
        root.chordsVersionIndex = idx;
        root.chordsLoading = true;
        root.chordsError = "";
        root.chordsKey = 0;
        root._chordsPendingKey = root.chordsTrackKey || currentChordsKey();
        const cmd = uniqueCmd("python3 " + shellQuote(chordsScriptPath) + " fetch"
            + " --url " + shellQuote(String(v.url))
            + " --id " + shellQuote(String(v.id || ""))
            + " --title " + shellQuote(root.title.trim())
            + " --artist " + shellQuote(trackArtist()));
        root._chordsFetchCmd = cmd;
        chordsRunner.run(cmd);
    }

    function handleChordsResult(cmd, exitCode, stdout, stderr) {
        if (root.stopping) {
            return;
        }
        const isSearch = cmd !== "" && cmd === root._chordsSearchCmd;
        const isFetch = cmd !== "" && cmd === root._chordsFetchCmd;
        if (!isSearch && !isFetch) {
            return;
        }
        if (isSearch) {
            root._chordsSearchCmd = "";
        } else {
            root._chordsFetchCmd = "";
        }
        if (root._chordsPendingKey !== currentChordsKey()) {
            root.chordsLoading = false;
            return;
        }
        let data = null;
        try {
            data = JSON.parse(String(stdout || "").trim());
        } catch (e) {
            root.chordsLoading = false;
            const errLine = String(stderr || "").trim().split("\n").pop();
            root.chordsError = errLine || i18n("Could not parse chord fetcher output");
            return;
        }
        if (!data || !data.ok) {
            root.chordsLoading = false;
            root.chordsError = (data && data.error) ? String(data.error) : i18n("Failed to fetch chords");
            return;
        }
        if (isSearch) {
            const versions = Array.isArray(data.versions) ? data.versions : [];
            root.chordsVersions = versions;
            if (versions.length === 0) {
                root.chordsLoading = false;
                root.chordsError = i18n("No guitar chords found for this song");
                return;
            }
            root.selectChordsVersion(0);
            return;
        }
        let text = String(data.text || "");
        if (text.length > root._chordsMaxChars) {
            text = text.slice(0, root._chordsMaxChars) + "\n…";
        }
        root.chordsText = text;
        root.chordsTitle = String(data.title || root.title || "");
        root.chordsVersionLabel = String(data.version_label || "");
        root.chordsCapo = Math.max(0, Math.floor(Number(data.capo) || 0));
        root.chordsError = "";
        root.chordsLoading = false;
    }

    RunCommand {
        id: chordsRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            root.handleChordsResult(cmd, exitCode, stdout, stderr);
        }
    }

    RunCommand {
        id: controlRunner
    }

    Timer {
        id: karaokeTimer
        onTriggered: root.karaokeWanted ? root.startKaraoke() : root.stopKaraoke(false)
    }

    Timer {
        id: karaokeStopTimer
        interval: 1500
        onTriggered: {
            root.forceStopKaraoke();
            if (root.karaokeWanted && !root.stopping) {
                root.startKaraoke();
            }
        }
    }

    // Pop writer-synced stem telemetry (70 ms ahead of speakers) into stemEnergy.
    Timer {
        id: stemEnergyTimer
        interval: 50
        repeat: true
        running: root.stemsAvailable && !root.stopping
        onTriggered: root.flushStemEnergyQueue()
    }

    Timer {
        id: pitchTimer
        interval: 50
        repeat: true
        running: root.stemsAvailable && !root.stopping
        onTriggered: root.flushPitchQueue()
    }

    // Only active when karaoke is running center-cancel because of a fallback: the
    // configured Python was missing at launch (e.g. drive unmounted), or the GPU warmup
    // measured slow on a cold GPU and auto mode gave up. Rechecks every 15 s and
    // gracefully restarts karaoke once the configured Python is executable (for a slow
    // GPU the first attempt's warmup passes have ramped the clocks by then). Capped at
    // two restarts per toggle-on so a genuinely slow GPU does not loop forever.
    Timer {
        id: karaokeRecheckTimer
        interval: 15000
        repeat: true
        running: root.karaokeWanted && !root.stopping
            && root.karaokeState === "running"
            && root.karaokeEngineName === "center"
            && root.karaokeEngine !== "center"
            && root.karaokeUsedFallback
            && root.karaokeRechecks < 2
            && root.karaokePython.trim() !== ""
            && !karaokeStopTimer.running
        onTriggered: {
            const py = root.karaokePython.trim();
            if (py === "") {
                return;
            }
            root.karaokeProbeCmd = root.uniqueCmd("test -x " + root.shellQuote(py));
            karaokeProbeRunner.run(root.karaokeProbeCmd);
        }
    }

    RunCommand {
        id: karaokeProbeRunner
        onExited: function(cmd, exitCode) {
            if (root.stopping || cmd !== root.karaokeProbeCmd) {
                return;
            }
            root.karaokeProbeCmd = "";
            if (exitCode === 0 && root.karaokeWanted && root.karaokeUsedFallback
                && root.karaokeRechecks < 2
                && root.karaokeEngineName === "center" && root.karaokeEngine !== "center") {
                root.karaokeUsedFallback = false;
                root.karaokeRechecks += 1;
                root.startKaraoke();
            }
        }
    }

    RunCommand {
        id: karaokeRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            if (root.stopping || cmd !== root.karaokeCmd) {
                return; // stopped on purpose
            }
            root.karaokeCmd = "";
            root.karaokePid = 0;
            if (root.karaokeState !== "error") {
                root.karaokeState = "error";
                root.clearStemEnergy();
                const lines = String(stderr || "").trim().split("\n");
                root.karaokeMessage = exitCode === 127
                    ? "Karaoke Python not found: " + (root.karaokePython.trim() || "python3")
                    : (lines[lines.length - 1] || "Karaoke stopped unexpectedly");
            }
        }
    }

    WebSocketServer {
        id: server
        listen: true
        onClientConnected: function(webSocket) {
            let trusted = false;
            webSocket.onTextMessageReceived.connect(function(message) {
                let msg;
                try {
                    msg = JSON.parse(message);
                } catch (e) {
                    return;
                }
                if (!trusted) {
                    if (!msg || msg.key !== root.serverKey) {
                        webSocket.active = false;
                        return;
                    }
                    trusted = true;
                }
                root.handleMessage(webSocket, msg);
            });
            webSocket.onStatusChanged.connect(function(status) {
                if (status === WebSocket.Closed || status === WebSocket.Error) {
                    root.socketClosed(webSocket);
                }
            });
        }
    }
}
