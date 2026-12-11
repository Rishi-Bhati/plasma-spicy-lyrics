import QtQuick
import QtWebSockets
import org.kde.plasma.plasmoid

Item {
    id: root

    property string players: ""
    property string profanityFilter: "none"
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
    property string spotifyRedirectUri: "http://127.0.0.1:8898/login"

    // Local lyric store ("Save lyrics locally for offline playback")
    property bool saveLyrics: true
    property string lyricsSaveDir: "~/.local/share/plasma-spicy-lyrics/lyrics"
    readonly property string effectiveSaveDir: saveLyrics ? (lyricsSaveDir.trim() !== "" ? lyricsSaveDir.trim() : "~/.local/share/plasma-spicy-lyrics/lyrics") : ""

    readonly property string waybarBundledPath: Qt.resolvedUrl("tools/waybar-lyric").toString().replace(/^file:\/\//, "")
    // System waybar-lyric wins; the bundled copy (built by install.sh) is the last resort.
    readonly property string waybarLyricCmd: "$(command -v waybar-lyric || { [ -x \"$HOME/.local/bin/waybar-lyric\" ] && printf '%s' \"$HOME/.local/bin/waybar-lyric\"; } || printf '%s' \"" + waybarBundledPath + "\")"
    readonly property string bridgePath: Qt.resolvedUrl("tools/lyricBridge").toString().replace(/^file:\/\//, "")
    readonly property string spotifyScriptPath: Qt.resolvedUrl("tools/spotifyDirect.py").toString().replace(/^file:\/\//, "")
    readonly property string storeScriptPath: Qt.resolvedUrl("tools/lyricsStore.py").toString().replace(/^file:\/\//, "")

    property bool connected: false
    property bool offline: false
    property bool retrying: false
    property string activeSource: "mpris" // "mpris" | "spotify"
    property string lastActiveSource: "mpris"
    property bool spotifyAuthNeeded: false

    property var mprisSocket: null
    property var spotifySocket: null
    property string bridgePid: ""
    property string spotifyPid: ""
    property bool stopping: false

    property string trackId: ""
    property string title: ""
    property string artist: ""
    property string artistsDisplay: ""
    property string album: ""
    property string coverUrl: ""
    property string status: "Stopped" // Playing | Paused | Stopped
    property string alt: "" // lyric | music | getting | no_lyric | paused | ""
    property real percentage: 0
    property double lengthNs: 0
    property double serverPosNs: 0
    property double serverStampMs: 0 // wall clock when serverPosNs was received
    property double displayPosNs: 0
    property string fallbackText: ""
    property bool hasWordSync: false
    property bool fromStore: false // lyrics shown come from the local saved copy
    property string positionSource: "mpris" // "mpris" | "spotify" (where the clock comes from)

    // MPRIS-side local store state (Spotify Direct handles its own store in spotifyDirect.py)
    property var mprisLocal: ({ trackId: "", status: "idle", lines: [], hasWordSync: false })
    property string mprisBypassTrackId: "" // Retry Sync: ignore the saved copy for this track
    property string mprisSaveRequestedFor: ""
    property var pendingStoreCmds: ({})
    property int cmdSeq: 0
    property string statusHoldValue: ""
    property double statusHoldUntilMs: 0
    property int lastSpotifySeekMs: 0
    // Player paused from the widget. When it pauses, waybar-lyric may switch to another (paused)
    // player such as a browser tab; Play must resume the one we paused, not that one.
    property string lastPausedPlayer: ""
    property double lastPausedAtMs: 0

    property var lines: []
    property int activeLineIndex: -1

    property var mprisState: makeEmptyState()
    property var spotifyState: makeEmptyState()

    readonly property bool isPlaying: status === "Playing"
    readonly property bool hasTrack: trackId !== "" && alt !== "" && status !== "Stopped"

    function makeEmptyState() {
        return {
            trackId: "",
            player: "",
            title: "",
            artist: "",
            artistsDisplay: "",
            album: "",
            coverUrl: "",
            status: "Stopped",
            alt: "",
            percentage: 0,
            lengthNs: 0,
            serverPosNs: 0,
            serverStampMs: 0,
            fallbackText: "",
            lines: [],
            hasWordSync: false,
            srcLines: [],
            srcHasWordSync: false,
            fromStore: false,
            rawPosNs: -1,
            artists: [],
            url: "",
            spotifyId: "",
            authNeeded: false
        };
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
            const lineText = String(item.line || "").trim();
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
                    text: trimmed,
                    startNs: Number(w.start || timeNs),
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
            runStoreCmd("offset-get", id, "offset-get" + offsetArgs(trackArtist(), root.title));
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
            runStoreCmd("offset-set", p.trackId, "offset-set" + offsetArgs(p.artist, p.title) + " --ms " + p.ms);
        }
    }

    // Where the audio is right now, from the player clock (not the smoothed display clock).
    function liveAudioPosNs() {
        if (root.isPlaying && root.serverStampMs > 0) {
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

    function spotifyIdFrom(value) {
        const m = String(value || "").match(/(?:spotify:track:|open\.spotify\.com\/track\/|spotify-direct-)([A-Za-z0-9]{22})/);
        return m ? m[1] : "";
    }

    function normTitle(s) {
        return String(s || "").toLowerCase()
            .replace(/\s+[-–—]\s+.*$/, "")
            .replace(/\s*[\(\[][^\)\]]*[\)\]]/g, "")
            .replace(/[^\w\u00C0-\uFFFF]+/g, " ")
            .trim();
    }

    function mprisPlayerName(playerName) {
        return String(playerName || "").replace(/^org\.mpris\.MediaPlayer2\./, "");
    }

    function updateSourceState(st, msg, isMpris) {
        const newId = String(msg.id || "");
        const newAlt = String(msg.alt || "");
        const info = msg.info || {};
        st.authNeeded = Boolean(msg.authNeeded);

        if (newId === "" && newAlt === "") {
            st.trackId = "";
            st.player = "";
            st.title = "";
            st.artist = "";
            st.artistsDisplay = "";
            st.artists = [];
            st.url = "";
            st.spotifyId = "";
            st.album = "";
            st.coverUrl = "";
            st.status = "Stopped";
            st.alt = "";
            st.percentage = 0;
            st.lengthNs = 0;
            st.serverPosNs = 0;
            st.serverStampMs = Date.now();
            st.rawPosNs = -1;
            st.lines = [];
            st.hasWordSync = false;
            st.srcLines = [];
            st.srcHasWordSync = false;
            st.fromStore = false;
            st.fallbackText = "";
            return false;
        }

        const trackChanged = (newId !== st.trackId);
        const prevStatus = st.status;
        st.trackId = newId;
        st.player = String(msg.player || info.player || "");
        st.alt = newAlt;
        st.percentage = Number(msg.percentage || 0);
        st.fallbackText = String(msg.text || "").replace(/<[^>]+>/g, "");

        if (info && typeof info === "object") {
            st.title = String(info.title || "");
            st.artist = String(info.artist || "");
            const artistList = Array.isArray(info.artists) ? info.artists : [];
            st.artists = artistList;
            st.artistsDisplay = artistList.length > 0 ? artistList.join(", ") : st.artist;
            st.album = String(info.album || "");
            st.coverUrl = String(info.cover || "");
            st.url = String(info.url || "");
            st.spotifyId = String(info.spotifyId || "") || spotifyIdFrom(st.url);
            st.status = String(info.status || "Stopped");
            st.lengthNs = Number(info.length || 0);

            // Clock anchor. Some MPRIS players (spotifast) only refresh Position about once a
            // second, so a repeated raw value is a stale reading, not "the song is here now".
            // Re-anchoring on it would pull the clock up to ~1s behind the audio. Keep the
            // previous anchor until the raw value actually moves (or the status/track changes).
            const rawPos = Number(info.position || 0);
            const now = Date.now();
            let reanchor = true;
            if (isMpris && !trackChanged && st.status === "Playing" && prevStatus === "Playing"
                && rawPos === st.rawPosNs) {
                const expected = st.serverPosNs + (now - st.serverStampMs) * 1000000;
                if (expected - rawPos >= 0 && expected - rawPos < 1600000000) {
                    reanchor = false;
                }
            }
            st.rawPosNs = rawPos;
            if (reanchor) {
                st.serverPosNs = rawPos;
                st.serverStampMs = now;
            }
        }

        if (Array.isArray(msg.lines)) {
            const norm = normalizeLines(msg.lines, st.lengthNs);
            st.srcLines = norm.lines;
            st.srcHasWordSync = norm.hasWordSync;
        } else if (trackChanged) {
            st.srcLines = [];
            st.srcHasWordSync = false;
        }

        if (isMpris) {
            resolveMprisLines(st);
        } else {
            st.lines = st.srcLines;
            st.hasWordSync = st.srcHasWordSync;
            st.fromStore = Boolean(msg.fromStore);
        }
        return trackChanged;
    }

    // Saved lyrics win over whatever waybar-lyric reports ("getting", "no_lyric", offline...),
    // unless the user hit Retry Sync for this track.
    function resolveMprisLines(st) {
        const loc = root.mprisLocal;
        const useLocal = root.saveLyrics && st.trackId !== "" && loc.trackId === st.trackId
            && loc.status === "found" && root.mprisBypassTrackId !== st.trackId;
        if (useLocal) {
            st.lines = loc.lines;
            st.hasWordSync = loc.hasWordSync;
            st.fromStore = true;
            if (st.alt === "getting" || st.alt === "no_lyric" || st.alt === "") {
                st.alt = st.status === "Playing" ? "lyric" : "paused";
            }
        } else {
            st.lines = st.srcLines;
            st.hasWordSync = st.srcHasWordSync;
            st.fromStore = false;
        }
    }

    function runStoreCmd(kind, trackId, args) {
        root.cmdSeq += 1;
        const cmd = "python3 " + shellQuote(storeScriptPath) + " " + args + " --tag " + shellQuote(trackId + "#" + root.cmdSeq);
        const pend = root.pendingStoreCmds;
        pend[cmd] = { kind: kind, trackId: trackId };
        storeRunner.run(cmd);
    }

    function requestLocalLookup(st) {
        if (!root.saveLyrics || st.trackId === "") {
            root.mprisLocal = { trackId: st.trackId, status: "disabled", lines: [], hasWordSync: false };
            return;
        }
        root.mprisLocal = { trackId: st.trackId, status: "pending", lines: [], hasWordSync: false };
        runStoreCmd("lookup", st.trackId,
            "lookup --dir " + shellQuote(root.effectiveSaveDir)
            + " --title " + shellQuote(st.title)
            + " --artist " + shellQuote(st.artist)
            + " --artists " + shellQuote(JSON.stringify(st.artists || []))
            + " --url " + shellQuote(st.url)
            + " --duration-ms " + Math.round(st.lengthNs / 1000000));
    }

    // Persist lyrics waybar-lyric found for an MPRIS track (any player: spotifast, VLC, Brave...).
    function maybeSaveMpris() {
        const st = root.mprisState;
        if (!root.saveLyrics || st.trackId === "" || st.srcLines.length === 0) {
            return;
        }
        if (root.mprisSaveRequestedFor === st.trackId) {
            return;
        }
        const loc = root.mprisLocal;
        const bypass = root.mprisBypassTrackId === st.trackId;
        if (!bypass && !(loc.trackId === st.trackId && loc.status === "missing")) {
            return;
        }
        root.mprisSaveRequestedFor = st.trackId;
        mprisSaveTimer.trackId = st.trackId;
        mprisSaveTimer.force = bypass;
        mprisSaveTimer.restart();
    }

    function handleStoreResult(cmd, stdout) {
        const pend = root.pendingStoreCmds;
        const req = pend[cmd];
        delete pend[cmd];
        if (!req) {
            return;
        }
        let res = {};
        try {
            res = JSON.parse(String(stdout || "").trim() || "{}");
        } catch (e) {
            res = {};
        }
        const st = root.mprisState;
        if (req.kind === "offset-get") {
            if (req.trackId === root.trackOffsetFor && !root.trackOffsetLoaded) {
                root.trackOffsetLoaded = true;
                const ms = Number(res.ms || 0);
                if (!root.trackOffsetTouched) {
                    const cache = root.trackOffsetCache;
                    cache[req.trackId] = ms;
                    root.trackOffsetMs = ms;
                }
            }
            return;
        }
        if (req.kind === "offset-set") {
            return;
        }
        if (req.kind === "lookup") {
            if (root.mprisLocal.trackId !== req.trackId) {
                return;
            }
            if (res.found && Array.isArray(res.lines) && res.lines.length > 0) {
                const norm = normalizeLines(res.lines, st.trackId === req.trackId ? st.lengthNs : 0);
                root.mprisLocal = { trackId: req.trackId, status: "found", lines: norm.lines, hasWordSync: norm.hasWordSync };
            } else {
                root.mprisLocal = { trackId: req.trackId, status: "missing", lines: [], hasWordSync: false };
            }
            if (st.trackId === req.trackId) {
                resolveMprisLines(st);
                maybeSaveMpris();
                applyActiveState(chooseActiveSource());
            }
        } else if (req.kind === "retry") {
            if (st.trackId !== req.trackId) {
                return;
            }
            if (res.online === false) {
                // Offline: keep showing the saved copy instead of dropping it.
                root.retrying = false;
                root.offline = true;
                return;
            }
            root.mprisBypassTrackId = req.trackId;
            root.mprisSaveRequestedFor = "";
            resolveMprisLines(st);
            if (root.mprisSocket && root.mprisSocket.status === WebSocket.Open) {
                root.mprisSocket.sendTextMessage(JSON.stringify({ type: "retry" }));
            } else {
                root.restartBridge();
            }
        }
    }

    // Spotify Direct and a local Spotify MPRIS client (spotifast/spotify) playing the same track.
    function localSpotifyMatch() {
        const sp = root.spotifyState;
        const mp = root.mprisState;
        if (sp.trackId === "" || mp.trackId === "" || !isSpotifyMprisPlayer(mp.player) || mp.status === "Stopped") {
            return false;
        }
        if (sp.spotifyId !== "" && mp.spotifyId !== "") {
            return sp.spotifyId === mp.spotifyId;
        }
        return normTitle(sp.title) !== "" && normTitle(sp.title) === normTitle(mp.title);
    }

    function chooseActiveSource() {
        if (!root.spotifyEnabled || root.spotifyClientId.trim() === "") {
            return "mpris";
        }
        const sp = root.spotifyState;
        const mp = root.mprisState;

        if (sp.status === "Playing" && sp.trackId !== "") {
            return "spotify";
        }
        if (mp.status === "Playing" && mp.trackId !== "") {
            if (!isSpotifyMprisPlayer(mp.player)) {
                return "mpris";
            }
            if (sp.authNeeded || root.spotifyPid === "" || sp.trackId === "") {
                return "mpris";
            }
        }
        if (root.lastActiveSource === "spotify" && sp.trackId !== "" && !sp.authNeeded) {
            return "spotify";
        }
        if (mp.trackId !== "") {
            return "mpris";
        }
        if (sp.trackId !== "" && !sp.authNeeded) {
            return "spotify";
        }
        return "mpris";
    }

    function applyActiveState(sourceName) {
        const sourceChanged = (sourceName !== root.activeSource);
        root.activeSource = sourceName;
        const st = (sourceName === "spotify") ? root.spotifyState : root.mprisState;
        const mp = root.mprisState;
        const local = (sourceName === "spotify") && localSpotifyMatch();

        // Clock + play state: when the track is playing on this machine (spotifast/spotify via
        // MPRIS), follow the local audio rather than the Web API's progress_ms estimate.
        const clock = local ? mp : st;
        let status = local ? mp.status : st.status;
        // Optimistic Play/Pause: keep the requested state until the source confirms it (the Web
        // API can report the old state for a few seconds), then drop the hold.
        if (Date.now() < root.statusHoldUntilMs) {
            if (status === root.statusHoldValue) {
                root.statusHoldUntilMs = 0;
            } else {
                status = root.statusHoldValue;
            }
        }
        if (status === "Playing") {
            root.lastActiveSource = sourceName;
        }
        root.positionSource = (sourceName === "spotify" && !local) ? "spotify" : "mpris";

        root.spotifyAuthNeeded = root.spotifyEnabled && root.spotifyClientId.trim() !== "" && root.spotifyState.authNeeded;

        // Lyrics: Spotify Direct first; if it found none but waybar-lyric (or the local store)
        // has them for the same local track, use those.
        let lines = st.lines;
        let hasWordSync = st.hasWordSync;
        let fromStore = st.fromStore;
        let alt = st.alt;
        if (local && st.lines.length === 0 && st.alt !== "getting" && mp.lines.length > 0) {
            lines = mp.lines;
            hasWordSync = mp.hasWordSync;
            fromStore = mp.fromStore;
            alt = mp.alt;
        }
        if (lines.length > 0 && (alt === "lyric" || alt === "paused")) {
            alt = status === "Playing" ? "lyric" : "paused";
        }

        const trackChanged = sourceChanged || (st.trackId !== root.trackId);
        root.trackId = st.trackId;
        root.title = st.title;
        root.artist = st.artist;
        root.artistsDisplay = st.artistsDisplay;
        root.album = st.album;
        root.coverUrl = st.coverUrl;
        root.status = status;
        root.alt = alt;
        if (alt !== "getting") {
            root.retrying = false;
        }
        if (alt === "lyric" && !fromStore) {
            root.offline = false;
        }
        root.percentage = st.percentage;
        root.lengthNs = st.lengthNs;
        root.fallbackText = st.fallbackText;
        root.hasWordSync = hasWordSync;
        root.fromStore = fromStore;

        root.serverPosNs = clock.serverPosNs;
        root.serverStampMs = clock.serverStampMs;
        const target = (status === "Playing")
            ? clock.serverPosNs + (Date.now() - clock.serverStampMs) * 1000000 + root.offsetNs
            : clock.serverPosNs + root.offsetNs;
        if (trackChanged || status !== "Playing" || Math.abs(root.displayPosNs - target) > 400000000) {
            root.displayPosNs = target;
        }

        if (root.lines !== lines) {
            root.lines = lines;
        }
        root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
    }

    function handleTick(msg, sourceName) {
        const prevMprisId = root.mprisState.trackId;
        const prevMprisStatus = root.mprisState.status;
        if (sourceName === "spotify") {
            updateSourceState(root.spotifyState, msg, false);
            if (msg.offline === true) {
                root.offline = true;
            } else if (String(msg.id || "") !== "" && root.activeSource === "spotify") {
                root.offline = false;
            }
        } else {
            const changed = updateSourceState(root.mprisState, msg, true);
            if (changed) {
                root.mprisBypassTrackId = "";
                root.mprisSaveRequestedFor = "";
                requestLocalLookup(root.mprisState);
                resolveMprisLines(root.mprisState);
            }
            maybeSaveMpris();
            if (root.spotifyEnabled && root.spotifyClientId.trim() !== ""
                && isSpotifyMprisPlayer(root.mprisState.player)
                && (root.mprisState.trackId !== prevMprisId || root.mprisState.status !== prevMprisStatus)) {
                sendSpotifyCmd("poll", 0);
            }
        }
        const chosen = chooseActiveSource();
        if (chosen === sourceName || chosen !== root.activeSource
            || (chosen === "spotify" && sourceName === "mpris" && localSpotifyMatch())) {
            applyActiveState(chosen);
        }
    }

    function startBridge() {
        if (!server.url || server.url.toString() === "") {
            return;
        }
        stopBridge();
        const cmd = shellQuote(bridgePath)
            + " " + shellQuote(server.url.toString())
            + " " + shellQuote(root.players)
            + " " + shellQuote(root.profanityFilter);
        bridgeRunner.run(cmd);
    }

    function stopBridge() {
        if (root.mprisSocket) {
            root.mprisSocket.active = false;
            root.mprisSocket = null;
        }
        if (bridgePid !== "") {
            controlRunner.run("kill -TERM " + bridgePid + " 2>/dev/null || true");
            bridgePid = "";
        }
    }

    function startSpotify() {
        stopSpotify();
        if (!server.url || server.url.toString() === "") {
            return;
        }
        const cid = root.spotifyClientId.trim();
        if (!root.spotifyEnabled || cid === "") {
            root.spotifyState = makeEmptyState();
            applyActiveState(chooseActiveSource());
            return;
        }
        const cmd = "python3 " + shellQuote(spotifyScriptPath)
            + " " + shellQuote(server.url.toString())
            + " " + shellQuote(cid)
            + " " + shellQuote(root.spotifyClientSecret.trim())
            + " " + shellQuote(root.effectiveSaveDir);
        spotifyRunner.run(cmd);
    }

    function stopSpotify() {
        if (root.spotifySocket) {
            root.spotifySocket.active = false;
            root.spotifySocket = null;
        }
        if (spotifyPid !== "") {
            controlRunner.run("kill -TERM " + spotifyPid + " 2>/dev/null || true");
            spotifyPid = "";
        }
    }

    function restartBridge() {
        restartTimer.restart();
    }

    function restartSpotify() {
        spotifyRestartTimer.restart();
    }

    onPlayersChanged: restartBridge()
    onProfanityFilterChanged: restartBridge()
    onSpotifyEnabledChanged: restartSpotify()
    onSpotifyClientIdChanged: restartSpotify()
    onSpotifyClientSecretChanged: restartSpotify()
    onEffectiveSaveDirChanged: {
        restartSpotify();
        root.mprisLocal = { trackId: "", status: "idle", lines: [], hasWordSync: false };
        if (root.mprisState.trackId !== "") {
            requestLocalLookup(root.mprisState);
        }
    }

    Component.onDestruction: {
        stopping = true;
        flushOffsetSave();
        stopBridge();
        stopSpotify();
    }

    function retrySync() {
        root.retrying = true;
        if (root.activeSource === "spotify" && root.spotifySocket && root.spotifySocket.status === WebSocket.Open) {
            // spotifyDirect.py bypasses the saved copy, refetches online and overwrites it.
            root.spotifySocket.sendTextMessage(JSON.stringify({ type: "cmd", action: "retry" }));
            return;
        }
        const st = root.mprisState;
        if (root.saveLyrics && st.trackId !== "") {
            // Drop waybar-lyric's cached copy (only when online) so the refetch really hits the
            // network, then ignore our saved copy for this track and overwrite it with the result.
            runStoreCmd("retry", st.trackId, "retry-waybar --id " + shellQuote(st.trackId));
            return;
        }
        if (root.mprisSocket && root.mprisSocket.status === WebSocket.Open) {
            root.mprisSocket.sendTextMessage(JSON.stringify({ type: "retry" }));
        } else {
            root.restartBridge();
        }
    }

    function sendSpotifyCmd(action, posMs) {
        if (root.spotifySocket && root.spotifySocket.status === WebSocket.Open) {
            root.spotifySocket.sendTextMessage(JSON.stringify({
                type: "cmd",
                action: action,
                posMs: posMs || 0
            }));
            return true;
        }
        return false;
    }

    // Local MPRIS control. waybar-lyric's control subcommands do not accept -p/--players, so a
    // specific player is targeted with playerctl (falling back to waybar-lyric's own choice).
    // action: "play-pause" | "next" | "previous" | "seek"
    function runPlayerControl(action, posMs, playerName) {
        let wlArgs = action;
        let pcArgs = action;
        if (action === "seek") {
            const ms = Math.max(0, Math.round(posMs || 0));
            wlArgs = "position " + ms + "ms";
            pcArgs = "position " + (ms / 1000).toFixed(3);
        }
        const wl = waybarLyricCmd + " -q " + wlArgs;
        root.cmdSeq += 1;
        let cmd;
        if (playerName && playerName !== "") {
            cmd = "if command -v playerctl >/dev/null 2>&1; then playerctl -p " + shellQuote(playerName) + " " + pcArgs
                + "; else " + wl + "; fi";
        } else {
            cmd = wl;
        }
        // Unique suffix: the executable engine ignores a source that is still connected, which
        // used to swallow quick repeated clicks.
        controlRunner.run(cmd + " # " + root.cmdSeq);
        if (root.spotifyEnabled && root.spotifySocket) {
            spotifyPollTimer.restart(); // let Spotify Direct see the change sooner
        }
    }

    // The local Spotify MPRIS client (spotifast/spotify) if one is present on this machine.
    function localSpotifyPlayer() {
        const mp = root.mprisState;
        if (mp.trackId !== "" && mp.status !== "Stopped" && isSpotifyMprisPlayer(mp.player)) {
            return mprisPlayerName(mp.player);
        }
        return "";
    }

    function holdStatus(value) {
        root.statusHoldValue = value;
        root.statusHoldUntilMs = Date.now() + 4000;
        root.status = value;
    }

    function transport(action, posMs) {
        if (root.activeSource === "spotify") {
            // Playing on this machine: drive the local client directly. Fast, and works when
            // the Web API refuses the command (403 for some Connect devices like spotifast).
            if (localSpotifyMatch()) {
                runPlayerControl(action, posMs, localSpotifyPlayer());
                return true;
            }
            if (action === "seek") {
                root.lastSpotifySeekMs = Math.round(posMs || 0);
            }
            if (sendSpotifyCmd(action, posMs)) {
                return true; // a failed cmd_result falls back to local MPRIS (see handleSpotifyCmdResult)
            }
            const lp = localSpotifyPlayer();
            if (lp === "") {
                return false;
            }
            runPlayerControl(action, posMs, lp);
            return true;
        }
        runPlayerControl(action, posMs, mprisPlayerName(root.mprisState.player));
        return true;
    }

    function handleSpotifyCmdResult(obj) {
        if (obj.ok) {
            return;
        }
        const action = String(obj.action || "");
        const lp = localSpotifyPlayer();
        if (lp !== "" && (action === "play-pause" || action === "next" || action === "previous" || action === "seek")) {
            runPlayerControl(action, root.lastSpotifySeekMs, lp);
            return;
        }
        // Nothing local to fall back to: drop the optimistic state change.
        root.statusHoldUntilMs = 0;
        applyActiveState(chooseActiveSource());
    }

    // MPRIS player name the transport would act on ("" = Spotify Web API / remote device).
    function controlTarget() {
        if (root.activeSource === "spotify") {
            return localSpotifyMatch() ? localSpotifyPlayer() : "";
        }
        return mprisPlayerName(root.mprisState.player);
    }

    function playPause() {
        const was = root.status;
        const resuming = was !== "Playing";
        const target = controlTarget();
        let ok = false;
        if (resuming && root.lastPausedPlayer !== "" && root.lastPausedPlayer !== target
            && Date.now() - root.lastPausedAtMs < 1800000) {
            runPlayerControl("play-pause", 0, root.lastPausedPlayer);
            ok = true;
        } else {
            ok = transport("play-pause", 0);
        }
        if (resuming) {
            root.lastPausedPlayer = "";
        } else if (ok) {
            root.lastPausedPlayer = target;
            root.lastPausedAtMs = Date.now();
        }
        if (ok) {
            holdStatus(was === "Playing" ? "Paused" : "Playing");
            if (root.status !== "Playing") {
                root.serverPosNs = root.displayPosNs - root.offsetNs;
                root.serverStampMs = Date.now();
            }
        }
    }

    function nextTrack() {
        transport("next", 0);
    }

    function previousTrack() {
        transport("previous", 0);
    }

    // Move the visible clock immediately; the player catches up on its next update.
    function setLocalClock(posNs) {
        const clockSt = (root.positionSource === "spotify") ? root.spotifyState : root.mprisState;
        clockSt.serverPosNs = posNs;
        clockSt.serverStampMs = Date.now();
        clockSt.rawPosNs = -1;
        if (root.activeSource === "spotify" && root.positionSource !== "spotify") {
            root.spotifyState.serverPosNs = posNs;
            root.spotifyState.serverStampMs = Date.now();
        }
        root.serverPosNs = posNs;
        root.serverStampMs = Date.now();
        root.displayPosNs = posNs + root.offsetNs;
    }

    function seekToSeconds(sec) {
        const ms = Math.max(0, Math.round(sec * 1000));
        setLocalClock(ms * 1000000);
        transport("seek", ms);
    }

    function seekToLine(lineIndex) {
        if (lineIndex >= 0 && lineIndex < root.lines.length) {
            // The line is sung at (lyric time - offset) in the audio.
            const posNs = Math.max(0, root.lines[lineIndex].timeNs - root.offsetNs);
            setLocalClock(posNs);
            root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
            transport("seek", Math.round(posNs / 1000000));
        }
    }

    FrameAnimation {
        running: root.isPlaying && root.animationNeeded && (root.alt === "lyric" || root.alt === "music")
        onTriggered: {
            const expected = root.serverPosNs + (Date.now() - root.serverStampMs) * 1000000 + root.offsetNs;
            let nextPos = root.displayPosNs + frameTime * 1000000000;
            const err = expected - nextPos;
            if (Math.abs(err) > 400000000) {
                nextPos = expected;
            } else {
                nextPos += err * Math.min(1, frameTime * 3.0);
            }
            root.displayPosNs = (root.lengthNs > 0) ? Math.min(root.lengthNs, nextPos) : nextPos;
            const idx = root.computeActiveLineIndex(root.displayPosNs);
            if (idx !== root.activeLineIndex) {
                root.activeLineIndex = idx;
            }
        }
    }

    Timer {
        id: restartTimer
        interval: 150
        repeat: false
        onTriggered: {
            if (!root.stopping) {
                root.startBridge();
            }
        }
    }

    Timer {
        id: spotifyRestartTimer
        interval: 200
        repeat: false
        onTriggered: {
            if (!root.stopping) {
                root.startSpotify();
            }
        }
    }

    RunCommand {
        id: bridgeRunner
        onExited: function(cmd, exitCode) {
            root.bridgePid = "";
            if (!root.stopping && exitCode !== 0) {
                restartTimer.interval = 2000;
                restartTimer.restart();
            }
        }
    }

    RunCommand {
        id: spotifyRunner
        onExited: function(cmd, exitCode) {
            root.spotifyPid = "";
            if (!root.stopping && root.spotifyEnabled && root.spotifyClientId.trim() !== "" && exitCode !== 0) {
                spotifyRestartTimer.interval = 4000;
                spotifyRestartTimer.restart();
            }
        }
    }

    RunCommand {
        id: controlRunner
    }

    RunCommand {
        id: storeRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            root.handleStoreResult(cmd, stdout);
        }
    }

    Timer {
        id: offsetSaveTimer
        interval: 700
        repeat: false
        onTriggered: root.flushOffsetSave()
    }

    Timer {
        id: spotifyPollTimer
        interval: 700
        repeat: false
        onTriggered: root.sendSpotifyCmd("poll", 0)
    }

    Timer {
        id: mprisSaveTimer
        // Give waybar-lyric a moment to write its cache before the store reads it.
        interval: 1200
        repeat: false
        property string trackId: ""
        property bool force: false
        onTriggered: {
            if (root.saveLyrics && trackId !== "" && root.mprisState.trackId === trackId) {
                root.runStoreCmd("save", trackId,
                    "save-waybar --dir " + root.shellQuote(root.effectiveSaveDir)
                    + " --id " + root.shellQuote(trackId) + (force ? " --force" : ""));
            }
        }
    }

    WebSocketServer {
        id: server
        listen: true
        onUrlChanged: {
            if (server.url && server.url.toString() !== "") {
                restartTimer.interval = 100;
                restartTimer.restart();
                spotifyRestartTimer.interval = 120;
                spotifyRestartTimer.restart();
            }
        }
        onClientConnected: function(webSocket) {
            root.connected = true;
            webSocket.onTextMessageReceived.connect(function(message) {
                if (!message) {
                    return;
                }
                try {
                    const obj = JSON.parse(message);
                    if (obj.source === "spotify" || obj.type === "spotify_tick" || obj.type === "hello") {
                        if (root.spotifySocket && root.spotifySocket !== webSocket) {
                            root.spotifySocket.active = false;
                        }
                        root.spotifySocket = webSocket;
                        if (obj.type === "hello") {
                            root.spotifyPid = String(obj.pid || "");
                        } else if (obj.type === "spotify_tick") {
                            root.handleTick(obj, "spotify");
                        } else if (obj.type === "cmd_result") {
                            root.handleSpotifyCmdResult(obj);
                        }
                        return;
                    }

                    if (root.mprisSocket && root.mprisSocket !== webSocket) {
                        root.mprisSocket.active = false;
                    }
                    root.mprisSocket = webSocket;
                    if (obj.type === "pid") {
                        root.bridgePid = String(obj.pid || "");
                    } else if (obj.type === "net") {
                        root.offline = Boolean(obj.offline);
                    } else if (obj.type === "tick") {
                        root.handleTick(obj, "mpris");
                    }
                } catch (e) {
                }
            });
            webSocket.onStatusChanged.connect(function(status) {
                if (status === WebSocket.Closed || status === WebSocket.Error) {
                    if (root.mprisSocket === webSocket) {
                        root.mprisSocket = null;
                    }
                    if (root.spotifySocket === webSocket) {
                        root.spotifySocket = null;
                        root.spotifyState = root.makeEmptyState();
                        root.applyActiveState(root.chooseActiveSource());
                    }
                    root.connected = Boolean(root.mprisSocket || root.spotifySocket);
                }
            });
        }
    }
}
