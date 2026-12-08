import QtQuick
import QtWebSockets
import org.kde.plasma.plasmoid

Item {
    id: root

    property string players: ""
    property string profanityFilter: "none"
    property bool animationNeeded: true
    property int offsetMs: 0 // visual lead: positive shows lyrics earlier
    readonly property double offsetNs: offsetMs * 1000000

    property bool spotifyEnabled: false
    property string spotifyClientId: ""
    property string spotifyClientSecret: ""
    property string spotifyRedirectUri: "http://127.0.0.1:8898/login"

    readonly property string waybarLyricCmd: "$(command -v waybar-lyric || printf '%s' \"$HOME/.local/bin/waybar-lyric\")"
    readonly property string bridgePath: Qt.resolvedUrl("tools/lyricBridge").toString().replace(/^file:\/\//, "")
    readonly property string spotifyScriptPath: Qt.resolvedUrl("tools/spotifyDirect.py").toString().replace(/^file:\/\//, "")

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

    function updateSourceState(st, msg) {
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
            st.album = "";
            st.coverUrl = "";
            st.status = "Stopped";
            st.alt = "";
            st.percentage = 0;
            st.lengthNs = 0;
            st.serverPosNs = 0;
            st.serverStampMs = Date.now();
            st.lines = [];
            st.hasWordSync = false;
            st.fallbackText = "";
            return;
        }

        const trackChanged = (newId !== st.trackId);
        st.trackId = newId;
        st.player = String(msg.player || info.player || "");
        st.alt = newAlt;
        st.percentage = Number(msg.percentage || 0);
        st.fallbackText = String(msg.text || "").replace(/<[^>]+>/g, "");

        if (info && typeof info === "object") {
            st.title = String(info.title || "");
            st.artist = String(info.artist || "");
            const artistList = Array.isArray(info.artists) ? info.artists : [];
            st.artistsDisplay = artistList.length > 0 ? artistList.join(", ") : st.artist;
            st.album = String(info.album || "");
            st.coverUrl = String(info.cover || "");
            st.status = String(info.status || "Stopped");
            st.lengthNs = Number(info.length || 0);
            st.serverPosNs = Number(info.position || 0);
            st.serverStampMs = Date.now();
        }

        if (Array.isArray(msg.lines)) {
            const norm = normalizeLines(msg.lines, st.lengthNs);
            st.lines = norm.lines;
            st.hasWordSync = norm.hasWordSync;
        } else if (trackChanged && (newAlt === "getting" || newAlt === "no_lyric")) {
            st.lines = [];
            st.hasWordSync = false;
        }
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
            if (sp.authNeeded || root.spotifyPid === "") {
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
        if (st.status === "Playing") {
            root.lastActiveSource = sourceName;
        }

        root.spotifyAuthNeeded = root.spotifyEnabled && root.spotifyClientId.trim() !== "" && root.spotifyState.authNeeded;

        const trackChanged = sourceChanged || (st.trackId !== root.trackId);
        root.trackId = st.trackId;
        root.title = st.title;
        root.artist = st.artist;
        root.artistsDisplay = st.artistsDisplay;
        root.album = st.album;
        root.coverUrl = st.coverUrl;
        root.status = st.status;
        root.alt = st.alt;
        if (st.alt !== "getting") {
            root.retrying = false;
        }
        if (st.alt === "lyric") {
            root.offline = false;
        }
        root.percentage = st.percentage;
        root.lengthNs = st.lengthNs;
        root.fallbackText = st.fallbackText;
        root.hasWordSync = st.hasWordSync;

        root.serverPosNs = st.serverPosNs;
        root.serverStampMs = st.serverStampMs;
        const target = st.serverPosNs + root.offsetNs;
        if (trackChanged || st.status !== "Playing" || Math.abs(root.displayPosNs - target) > 400000000) {
            root.displayPosNs = target;
        }

        if (root.lines !== st.lines) {
            root.lines = st.lines;
        }
        root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
    }

    function handleTick(msg, sourceName) {
        const prevMprisId = root.mprisState.trackId;
        const prevMprisStatus = root.mprisState.status;
        if (sourceName === "spotify") {
            updateSourceState(root.spotifyState, msg);
        } else {
            updateSourceState(root.mprisState, msg);
            if (root.spotifyEnabled && root.spotifyClientId.trim() !== ""
                && isSpotifyMprisPlayer(root.mprisState.player)
                && (root.mprisState.trackId !== prevMprisId || root.mprisState.status !== prevMprisStatus)) {
                sendSpotifyCmd("poll", 0);
            }
        }
        const chosen = chooseActiveSource();
        if (chosen === sourceName || chosen !== root.activeSource) {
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
            + " " + shellQuote(root.spotifyClientSecret.trim());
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

    Component.onDestruction: {
        stopping = true;
        stopBridge();
        stopSpotify();
    }

    function retrySync() {
        root.retrying = true;
        if (root.activeSource === "spotify" && root.spotifySocket && root.spotifySocket.status === WebSocket.Open) {
            root.spotifySocket.sendTextMessage(JSON.stringify({ type: "cmd", action: "retry" }));
        } else if (root.mprisSocket && root.mprisSocket.status === WebSocket.Open) {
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

    function runPlayerControl(args) {
        let cmd = waybarLyricCmd + " -q";
        const plist = root.players.split(",").map(s => s.trim()).filter(s => s.length > 0);
        for (let i = 0; i < plist.length; i++) {
            cmd += " -p " + shellQuote(plist[i]);
        }
        cmd += " " + args;
        controlRunner.run(cmd);
    }

    function playPause() {
        if (root.activeSource === "spotify" && sendSpotifyCmd("play-pause", 0)) {
            return;
        }
        runPlayerControl("play-pause");
    }

    function nextTrack() {
        if (root.activeSource === "spotify" && sendSpotifyCmd("next", 0)) {
            return;
        }
        runPlayerControl("next");
    }

    function previousTrack() {
        if (root.activeSource === "spotify" && sendSpotifyCmd("previous", 0)) {
            return;
        }
        runPlayerControl("previous");
    }

    function seekToSeconds(sec) {
        const clamped = Math.max(0, Math.round(sec));
        root.serverPosNs = clamped * 1000000000;
        root.displayPosNs = root.serverPosNs + root.offsetNs;
        root.serverStampMs = Date.now();
        if (root.activeSource === "spotify" && sendSpotifyCmd("seek", clamped * 1000)) {
            return;
        }
        runPlayerControl("position " + clamped + "s");
    }

    function seekToLine(lineIndex) {
        if (lineIndex >= 0 && lineIndex < root.lines.length) {
            root.serverPosNs = root.lines[lineIndex].timeNs;
            root.displayPosNs = root.serverPosNs + Math.max(0, root.offsetNs);
            root.serverStampMs = Date.now();
            root.activeLineIndex = lineIndex;
            if (root.activeSource === "spotify" && sendSpotifyCmd("seek", Math.round(root.serverPosNs / 1000000))) {
                return;
            }
            runPlayerControl("position --lyric " + (lineIndex + 1));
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
