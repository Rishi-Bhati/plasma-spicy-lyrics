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
            if (realWords.length > 0) {
                anyWordSync = true;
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

            const lineEndNs = tokens.length > 0
                ? Math.max(tokens[tokens.length - 1].endNs, Math.min(nextTimeNs, timeNs + 8000000000))
                : nextTimeNs;

            out.push({
                index: i,
                timeNs: timeNs,
                nextTimeNs: nextTimeNs,
                endNs: lineEndNs,
                text: lineText,
                tokens: tokens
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
    onOffsetNsChanged: {
        const d = root.offsetNs - root.appliedOffsetNs;
        root.appliedOffsetNs = root.offsetNs;
        if (d !== 0) {
            root.displayPosNs = root.displayPosNs + d;
            root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
        }
    }

    onTrackIdChanged: Qt.callLater(root.loadTrackOffset)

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

    // Where the audio is right now, from the player clock (not the smoothed display clock).
    function liveAudioPosNs() {
        if (root.clockRunning) {
            return root.serverPosNs + (Date.now() - root.serverStampMs) * 1000000;
        }
        return root.audioPosNs;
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
        if (st.lines.length > 0 && st.provider !== "" && root.skipSources.indexOf(st.provider) < 0) {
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
        const pos = root.serverPosNs + run + root.offsetNs;
        return root.lengthNs > 0 ? Math.min(root.lengthNs + Math.max(0, root.offsetNs), pos) : pos;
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
        return sendSpotifyCmd(action, posMs) || (localSpotify() && sendPlayerCmd(action, posMs));
    }

    function localSpotify() {
        return root.mprisState.trackId !== "" && isSpotifyMprisPlayer(root.mprisState.player);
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
            root.serverPosNs = liveAudioPosNs(); // stop right here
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
        root.displayPosNs = posNs + root.offsetNs;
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

    RunCommand {
        id: controlRunner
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
