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

    readonly property string waybarLyricCmd: "$(command -v waybar-lyric || printf '%s' \"$HOME/.local/bin/waybar-lyric\")"
    readonly property string bridgePath: Qt.resolvedUrl("tools/lyricBridge").toString().replace(/^file:\/\//, "")

    property bool connected: false
    property bool offline: false
    property bool retrying: false
    property var activeSocket: null
    property string trackId: ""
    property string title: ""
    property string artist: ""
    property string artistsDisplay: ""
    property string album: ""
    property string coverUrl: ""
    property string status: "Stopped" // Playing | Paused | Stopped
    property string alt: "" // lyric | music | getting | no_lyric | ""
    property real percentage: 0
    property double lengthNs: 0
    property double serverPosNs: 0
    property double serverStampMs: 0 // wall clock when serverPosNs was received
    property double displayPosNs: 0
    property string fallbackText: ""
    property bool hasWordSync: false

    property var lines: []
    property int activeLineIndex: -1

    property string bridgePid: ""
    property bool stopping: false

    readonly property bool isPlaying: status === "Playing"
    readonly property bool hasTrack: trackId !== "" && alt !== "" && status !== "Stopped"

    function shellQuote(value) {
        return "'" + String(value).replace(/'/g, "'\\''") + "'";
    }

    function formatTimeNs(ns) {
        const totalSecs = Math.max(0, Math.floor(ns / 1000000000));
        const mins = Math.floor(totalSecs / 60);
        const secs = totalSecs % 60;
        return mins + ":" + (secs < 10 ? "0" : "") + secs;
    }

    function normalizeLines(rawLines, totalLengthNs) {
        if (!Array.isArray(rawLines) || rawLines.length === 0) {
            root.hasWordSync = false;
            return [];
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
                            const maxTail = Math.max(280000000, Math.min(nextTimeNs - rw.startNs, 1600000000));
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
                // Line-synced fallback: split into words with smooth line-level sweep
                const parts = lineText.split(/\s+/).filter(p => p.length > 0);
                const lineEnd = Math.max(timeNs + 400000000, Math.min(nextTimeNs, timeNs + 4000000000));
                const span = lineEnd - timeNs;
                const count = Math.max(1, parts.length);
                for (let k = 0; k < parts.length; k++) {
                    const s = timeNs + (span * k) / count;
                    const e = timeNs + (span * (k + 1)) / count;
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

        root.hasWordSync = anyWordSync;
        return out;
    }

    function computeActiveLineIndex(posNs) {
        const arr = root.lines;
        if (!arr || arr.length === 0) {
            return -1;
        }
        const target = posNs + 150000000; // activate lines slightly early so they are in place on time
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

    function handleTick(msg) {
        const newId = String(msg.id || "");
        const newAlt = String(msg.alt || "");
        const info = msg.info || {};

        if (newId === "" && newAlt === "") {
            root.trackId = "";
            root.title = "";
            root.artist = "";
            root.artistsDisplay = "";
            root.album = "";
            root.coverUrl = "";
            root.status = "Stopped";
            root.alt = "";
            root.percentage = 0;
            root.lengthNs = 0;
            root.serverPosNs = 0;
            root.displayPosNs = 0;
            root.lines = [];
            root.activeLineIndex = -1;
            root.fallbackText = "";
            return;
        }

        const trackChanged = (newId !== root.trackId);
        root.trackId = newId;
        root.alt = newAlt;
        if (newAlt !== "getting") {
            root.retrying = false;
        }
        if (newAlt === "lyric") {
            root.offline = false;
        }
        root.percentage = Number(msg.percentage || 0);
        root.fallbackText = String(msg.text || "").replace(/<[^>]+>/g, "");

        if (info && typeof info === "object") {
            root.title = String(info.title || "");
            root.artist = String(info.artist || "");
            const artistList = Array.isArray(info.artists) ? info.artists : [];
            root.artistsDisplay = artistList.length > 0 ? artistList.join(", ") : root.artist;
            root.album = String(info.album || "");
            root.coverUrl = String(info.cover || "");
            root.status = String(info.status || "Stopped");
            root.lengthNs = Number(info.length || 0);

            const pos = Number(info.position || 0);
            root.serverPosNs = pos;
            root.serverStampMs = Date.now();
            const target = pos + root.offsetNs;
            if (trackChanged || root.status !== "Playing" || Math.abs(root.displayPosNs - target) > 400000000) {
                root.displayPosNs = target;
            }
        }

        if (Array.isArray(msg.lines)) {
            root.lines = normalizeLines(msg.lines, root.lengthNs);
        } else if (trackChanged && (newAlt === "getting" || newAlt === "no_lyric")) {
            root.lines = [];
        }

        root.activeLineIndex = computeActiveLineIndex(root.displayPosNs);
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
        if (bridgePid !== "") {
            controlRunner.run("kill -TERM " + bridgePid + " 2>/dev/null || true");
            bridgePid = "";
        }
    }

    function restartBridge() {
        restartTimer.restart();
    }

    onPlayersChanged: restartBridge()
    onProfanityFilterChanged: restartBridge()

    Component.onDestruction: {
        stopping = true;
        stopBridge();
    }

    function retrySync() {
        root.retrying = true;
        if (root.activeSocket && root.activeSocket.status === WebSocket.Open) {
            root.activeSocket.sendTextMessage(JSON.stringify({ type: "retry" }));
        } else {
            root.restartBridge();
        }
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

    function playPause() { runPlayerControl("play-pause"); }
    function nextTrack() { runPlayerControl("next"); }
    function previousTrack() { runPlayerControl("previous"); }
    function seekToSeconds(sec) {
        const clamped = Math.max(0, Math.round(sec));
        root.serverPosNs = clamped * 1000000000;
        root.displayPosNs = root.serverPosNs + root.offsetNs;
        root.serverStampMs = Date.now();
        runPlayerControl("position " + clamped + "s");
    }
    function seekToLine(lineIndex) {
        if (lineIndex >= 0 && lineIndex < root.lines.length) {
            root.serverPosNs = root.lines[lineIndex].timeNs;
            root.displayPosNs = root.serverPosNs + Math.max(0, root.offsetNs);
            root.serverStampMs = Date.now();
            root.activeLineIndex = lineIndex;
            runPlayerControl("position --lyric " + (lineIndex + 1));
        }
    }

    FrameAnimation {
        running: root.isPlaying && root.animationNeeded && (root.alt === "lyric" || root.alt === "music")
        onTriggered: {
            // waybar-lyric only reports on change (every ~0.2-1.3s), so extrapolate the last
            // reported position with the wall clock and glide the display clock onto it.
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

    RunCommand {
        id: bridgeRunner
        onExited: function(cmd, exitCode) {
            root.connected = false;
            root.bridgePid = "";
            if (!root.stopping && exitCode !== 0) {
                restartTimer.interval = 2000;
                restartTimer.restart();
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
            }
        }
        onClientConnected: function(webSocket) {
            root.connected = true;
            root.activeSocket = webSocket;
            webSocket.onTextMessageReceived.connect(function(message) {
                if (!message) {
                    return;
                }
                try {
                    const obj = JSON.parse(message);
                    if (obj.type === "pid") {
                        root.bridgePid = String(obj.pid || "");
                    } else if (obj.type === "net") {
                        root.offline = Boolean(obj.offline);
                    } else if (obj.type === "tick") {
                        root.handleTick(obj);
                    }
                } catch (e) {
                }
            });
            webSocket.onStatusChanged.connect(function(status) {
                if (status === WebSocket.Closed || status === WebSocket.Error) {
                    root.connected = false;
                    if (root.activeSocket === webSocket) {
                        root.activeSocket = null;
                    }
                }
            });
        }
    }
}
