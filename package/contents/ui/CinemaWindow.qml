import QtQuick
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami

// Full-screen ("Cinema") shell. Owns the window, keyboard controls, the
// idle-controls fade and the top-right controls (theme picker, retry, exit —
// shared by every theme); the actual look is delegated to a theme component
// (ClassicCinemaTheme, MinimalCinemaTheme, ChalkCinemaTheme, WordCinemaTheme), selected via the
// "cinemaTheme" setting. Themes only affect this window.
Window {
    id: win

    required property var backend
    required property var mainRoot
    // A `value` from `themes` below — anything unknown falls back to the first (classic).
    property string cinemaTheme: "classic"
    // Lyric text size of the Classic theme (persisted by main.qml, like the theme)
    property real cinemaFontScale: 1.0
    readonly property real minFontScale: 0.6
    readonly property real maxFontScale: 2.0
    signal fontScaleChangeRequested(real scale)

    function setFontScale(scale) {
        wakeControls();
        const s = Math.round(Math.max(minFontScale, Math.min(maxFontScale, scale)) * 20) / 20;
        if (Math.abs(s - cinemaFontScale) > 0.001) {
            fontScaleChangeRequested(s);
        }
    }
    readonly property var themes: [
        { label: i18n("Classic"), sublabel: i18n("Album art + full lyrics"), value: "classic", component: classicThemeComponent },
        { label: i18n("Brat"), sublabel: i18n("Minimal — current word only"), value: "minimal", component: minimalThemeComponent },
        { label: i18n("Chalk"), sublabel: i18n("Hand-drawn words that act"), value: "chalk", component: chalkThemeComponent },
        { label: i18n("Word"), sublabel: i18n("Typed on an old CRT, with typos"), value: "word", component: wordThemeComponent }
    ]
    readonly property var activeTheme: themes.find(t => t.value === cinemaTheme) || themes[0]

    property bool controlsActive: true
    readonly property string screenName: keyRoot.Screen.name

    // Lyric timing panel. "Pinned" when opened on purpose (Sync chip / O key); a mouse-wheel or
    // arrow-key nudge only "peeks" it, and it hides again a few seconds after the last nudge.
    property bool syncOpen: false
    property bool syncPinned: false

    function openSync(pinned) {
        syncPinned = pinned || syncPinned;
        syncOpen = true;
        if (!syncPinned) {
            syncPeekTimer.restart();
        }
    }

    function closeSync() {
        syncOpen = false;
        syncPinned = false;
        syncPeekTimer.stop();
    }

    function syncInteracted() {
        wakeControls();
        if (syncOpen && !syncPinned) {
            syncPeekTimer.restart();
        }
    }

    function nudgeOffset(ms) {
        openSync(false);
        backend.adjustOffset(ms);
        syncInteracted();
    }

    property real wheelAcc: 0
    function wheelNudge(wheel) {
        wheelAcc += wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.angleDelta.x;
        const step = (wheel.modifiers & Qt.ShiftModifier) ? 10
            : ((wheel.modifiers & Qt.ControlModifier) ? 250 : 50);
        while (Math.abs(wheelAcc) >= 120) {
            nudgeOffset(wheelAcc > 0 ? step : -step); // wheel up = lyrics earlier
            wheelAcc += wheelAcc > 0 ? -120 : 120;
        }
    }

    readonly property bool inInterlude: {
        if (backend.alt === "music") {
            return true;
        }
        if (backend.activeLineIndex >= 0 && backend.activeLineIndex < backend.lines.length) {
            const line = backend.lines[backend.activeLineIndex];
            const gapToNext = line.nextTimeNs - line.endNs;
            return gapToNext > 3500000000 && backend.displayPosNs > (line.endNs + 900000000);
        }
        return false;
    }

    title: backend.title !== "" ? (backend.title + " — Spicy Lyrics") : i18n("Spicy Lyrics — Cinema")
    color: "#07090d"
    visible: true
    visibility: Window.FullScreen
    flags: Qt.Window | Qt.FramelessWindowHint

    function closeCinema() {
        if (mainRoot) {
            mainRoot.cinemaOpen = false;
        }
    }

    // Keep the screen awake and the system from sleeping while full screen is up.
    // A backgrounded systemd-inhibit holds idle+sleep locks; its pid comes back on
    // stdout and it is killed when this window goes away. If systemd-inhibit is
    // unavailable the pid stays 0 and nothing happens.
    property string inhibitCmd: ""
    property int inhibitPid: 0
    property int inhibitSeq: 0

    function startInhibitor() {
        if (inhibitPid > 0 || inhibitCmd !== "") {
            return;
        }
        inhibitSeq += 1;
        // A previous session may have leaked an inhibitor (it is backgrounded, so it
        // survives this process dying); clear stale ones before starting ours.
        inhibitRunner.run("pkill -f 'systemd-inhibi[t].*Spicy Lyrics' 2>/dev/null; true #" + inhibitSeq);
        inhibitCmd = "systemd-inhibit --what=idle:sleep --who='Spicy Lyrics'"
            + " --why='Full-screen lyrics are showing' sleep infinity & echo $! #" + inhibitSeq;
        inhibitRunner.run(inhibitCmd);
    }

    function stopInhibitor() {
        if (inhibitPid > 0) {
            inhibitRunner.run("kill " + inhibitPid + " 2>/dev/null");
            inhibitPid = 0;
        }
        inhibitCmd = "";
    }

    Component.onDestruction: {
        stopInhibitor();
        stopClipRecording();
    }

    RunCommand {
        id: inhibitRunner
        onExited: function(cmd, exitCode, exitStatus, stdout) {
            if (cmd !== win.inhibitCmd) {
                return;
            }
            win.inhibitCmd = "";
            const m = String(stdout || "").match(/\d+/);
            win.inhibitPid = m ? parseInt(m[0]) : 0;
        }
    }

    // Shift+R clip recorder: streams themeLoader frames to a temp dir at <=15 fps
    // while clipRecord.py captures default-sink audio and muxes an MP4.
    // Note: on 4K displays grabToImage readback + PNG encoding may run slower than 15 fps;
    // clipGrabPending keeps at most one frame in RAM at a time.
    readonly property string clipScriptPath: Qt.resolvedUrl("tools/clipRecord.py").toString().replace(/^file:\/\//, "")
    property bool clipRecording: false
    property bool clipMuxing: false
    property string clipDir: ""
    property string clipMktempCmd: ""
    property string clipRecordCmd: ""
    property int clipSeq: 0
    property int clipFrameIndex: 0
    property bool clipGrabPending: false
    property real clipStartMs: 0
    property int clipElapsedSec: 0

    function shellQuote(value) {
        return "'" + String(value).replace(/'/g, "'\\''") + "'";
    }

    function cleanupClipDir(dir) {
        if (dir !== "") {
            clipSeq += 1;
            clipCleanupRunner.run("rm -rf " + shellQuote(dir) + " #" + clipSeq);
        }
    }

    function startClipRecording() {
        if (clipRecording || clipMktempCmd !== "" || clipRecordCmd !== "") {
            return;
        }
        clipRecording = true;
        clipMuxing = false;
        clipElapsedSec = 0;
        clipFrameIndex = 0;
        clipGrabPending = false;
        clipSeq += 1;
        clipMktempCmd = "mktemp -d /tmp/spicylyrics-clip-XXXXXX #" + clipSeq;
        clipMktempRunner.run(clipMktempCmd);
    }

    function stopClipRecording() {
        clipFrameTimer.stop();
        if (clipRecordCmd !== "") {
            clipRecordRunner.stop(clipRecordCmd);
            clipRecordCmd = "";
        }
        if (clipMktempCmd !== "") {
            clipMktempRunner.stop(clipMktempCmd);
            clipMktempCmd = "";
        }
        const dir = clipDir;
        clipDir = "";
        clipRecording = false;
        clipMuxing = false;
        clipGrabPending = false;
        cleanupClipDir(dir);
    }

    function grabClipFrame() {
        if (!clipRecording || clipMuxing || clipDir === "" || clipGrabPending || !themeLoader.item) {
            return;
        }
        clipGrabPending = true;
        const targetDir = clipDir;
        themeLoader.grabToImage(function(result) {
            win.clipGrabPending = false;
            if (!win.clipRecording || win.clipMuxing || win.clipDir !== targetDir || !result) {
                return;
            }
            const padded = ("000000" + win.clipFrameIndex).slice(-6);
            if (result.saveToFile(targetDir + "/frame_" + padded + ".png")) {
                win.clipFrameIndex += 1;
            }
        });
    }

    Timer {
        id: clipFrameTimer
        interval: 67
        repeat: true
        running: false
        onTriggered: {
            const elapsedMs = Date.now() - win.clipStartMs;
            win.clipElapsedSec = Math.min(15, Math.floor(elapsedMs / 1000));
            if (elapsedMs >= 15000) {
                clipFrameTimer.stop();
                win.clipMuxing = true;
                return;
            }
            win.grabClipFrame();
        }
    }

    RunCommand {
        id: clipMktempRunner
        onExited: function(cmd, exitCode, exitStatus, stdout) {
            if (cmd !== win.clipMktempCmd) {
                return;
            }
            win.clipMktempCmd = "";
            const dir = String(stdout || "").trim();
            if (!win.clipRecording || exitCode !== 0 || dir === "") {
                win.clipRecording = false;
                return;
            }
            win.clipDir = dir;
            win.clipStartMs = Date.now();
            win.clipSeq += 1;
            const title = (win.backend && win.backend.title) ? String(win.backend.title) : "SpicyLyrics";
            win.clipRecordCmd = "python3 " + win.shellQuote(win.clipScriptPath)
                + " --dir " + win.shellQuote(dir)
                + " --duration 15 --fps 15 --title " + win.shellQuote(title)
                + " #" + win.clipSeq;
            clipRecordRunner.run(win.clipRecordCmd);
            clipFrameTimer.start();
            win.grabClipFrame();
        }
    }

    RunCommand {
        id: clipRecordRunner
        onExited: function(cmd) {
            if (cmd !== win.clipRecordCmd) {
                return;
            }
            clipFrameTimer.stop();
            win.clipRecordCmd = "";
            const dir = win.clipDir;
            win.clipDir = "";
            win.clipRecording = false;
            win.clipMuxing = false;
            win.clipGrabPending = false;
            win.cleanupClipDir(dir);
        }
    }

    RunCommand {
        id: clipCleanupRunner
    }

    function wakeControls() {
        controlsActive = true;
        idleTimer.restart();
    }

    // Qt Quick re-delivers hover events at the last cursor position whenever
    // the scene under it changes (every lyric/word animation frame), so a
    // parked mouse would keep the controls awake forever. Only wake on real
    // pointer movement.
    property point lastPointer: Qt.point(-1, -1)
    function pointerMoved(pos) {
        if (Math.abs(pos.x - lastPointer.x) < 2 && Math.abs(pos.y - lastPointer.y) < 2) {
            return;
        }
        lastPointer = pos;
        wakeControls();
    }

    // Top-right chip colors: dark ink on the light Brat background, white on
    // the dark Classic one.
    readonly property bool lightBackdrop: activeTheme.value === "minimal"
    readonly property color chipInk: lightBackdrop ? "#000000" : "#ffffff"
    function chipFill(alpha) {
        return lightBackdrop ? Qt.rgba(0, 0, 0, alpha * 0.8) : Qt.rgba(1, 1, 1, alpha);
    }

    readonly property bool stemsAvailable: Boolean(win.backend && win.backend.stemsAvailable)
    property int stemDeckActiveDrags: 0
    readonly property var stemDefs: {
        const order = ["vocals", "drums", "bass", "piano", "guitar", "other"];
        const src = (win.backend && win.backend.stemSources) || [];
        const names = src.length > 0 ? order.filter(k => src.indexOf(k) >= 0)
                                     : ["vocals", "drums", "bass", "other"];
        return names.map((k, i) => ({
            key: k, label: k.charAt(0).toUpperCase() + k.slice(1), hotkey: String(i + 1)
        }));
    }
    readonly property var stemPresets: [
        { id: "full", label: i18n("Full Mix"), gains: { vocals: 1, drums: 1, bass: 1, other: 1, guitar: 1, piano: 1 } },
        { id: "karaoke", label: i18n("Karaoke"), gains: { vocals: 0, drums: 1, bass: 1, other: 1, guitar: 1, piano: 1 } },
        { id: "acapella", label: i18n("Acapella"), gains: { vocals: 1, drums: 0, bass: 0, other: 0, guitar: 0, piano: 0 } },
        { id: "drums", label: i18n("Drums Only"), gains: { vocals: 0, drums: 1, bass: 0, other: 0, guitar: 0, piano: 0 } },
        { id: "bass", label: i18n("Bass Only"), gains: { vocals: 0, drums: 0, bass: 1, other: 0, guitar: 0, piano: 0 } },
        { id: "piano", label: i18n("Piano Only"), gains: { vocals: 0, drums: 0, bass: 0, other: 0, guitar: 0, piano: 1 } },
        { id: "guitar", label: i18n("Guitar Only"), gains: { vocals: 0, drums: 0, bass: 0, other: 0, guitar: 1, piano: 0 } }
    ]

    function stemGain(key) {
        if (win.backend && win.backend.stemGains && win.backend.stemGains[key] !== undefined) {
            return Math.max(0, Math.min(2, Number(win.backend.stemGains[key]) || 0));
        }
        return key === "vocals" ? 0 : 1;
    }

    function stemLevel(key) {
        if (win.backend && win.backend.stemEnergy && win.backend.stemEnergy[key] !== undefined) {
            return Math.max(0, Math.min(1, (Number(win.backend.stemEnergy[key]) || 0) * 3.5));
        }
        return 0;
    }

    function stemPresetMatches(gains) {
        return Math.abs(stemGain("vocals") - gains.vocals) < 0.01
            && Math.abs(stemGain("drums") - gains.drums) < 0.01
            && Math.abs(stemGain("bass") - gains.bass) < 0.01
            && Math.abs(stemGain("other") - gains.other) < 0.01
            && (gains.piano === undefined || Math.abs(stemGain("piano") - gains.piano) < 0.01)
            && (gains.guitar === undefined || Math.abs(stemGain("guitar") - gains.guitar) < 0.01);
    }

    // Emitted when the user picks a theme in the top-right picker; the owner
    // (main.qml) persists it to Plasmoid.configuration.cinemaTheme, which is
    // bound back to `cinemaTheme` above, so the switch applies immediately.
    signal themeChangeRequested(string theme)

    function setTheme(theme) {
        wakeControls();
        themeChangeRequested(theme);
    }

    onClosing: function(close) {
        close.accepted = false;
        closeCinema();
    }

    Component.onCompleted: {
        wakeControls();
        startInhibitor();
    }

    Timer {
        id: syncPeekTimer
        interval: 4500
        repeat: false
        onTriggered: {
            if (!win.syncPinned) {
                win.syncOpen = false;
            }
        }
    }

    Timer {
        id: idleTimer
        interval: 3200
        repeat: false
        onTriggered: win.controlsActive = false
    }

    Item {
        id: keyRoot
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: {
            if (win.syncOpen) {
                win.closeSync();
            } else {
                win.closeCinema();
            }
        }
        Keys.onPressed: function(event) {
            win.wakeControls();
            const fine = (event.modifiers & Qt.ShiftModifier) ? 100 : 10;
            if (event.key === Qt.Key_O) {
                if (win.syncOpen && win.syncPinned) {
                    win.closeSync();
                } else {
                    win.openSync(true);
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_T) {
                win.openSync(false);
                syncPanel.tap();
                event.accepted = true;
            } else if (event.key === Qt.Key_Up) {
                win.nudgeOffset(fine);
                event.accepted = true;
            } else if (event.key === Qt.Key_Down) {
                win.nudgeOffset(-fine);
                event.accepted = true;
            } else if (event.key === Qt.Key_Backspace && win.syncOpen) {
                win.backend.resetTrackOffset();
                win.syncInteracted();
                event.accepted = true;
            } else if (event.key === Qt.Key_Space) {
                win.backend.playPause();
                event.accepted = true;
            } else if (event.key === Qt.Key_Left) {
                win.backend.seekToSeconds(Math.max(0, (win.backend.audioPosNs / 1000000000) - 5));
                event.accepted = true;
            } else if (event.key === Qt.Key_Right) {
                const maxSec = win.backend.lengthNs > 0 ? (win.backend.lengthNs / 1000000000) : 1e9;
                win.backend.seekToSeconds(Math.min(maxSec, (win.backend.audioPosNs / 1000000000) + 5));
                event.accepted = true;
            } else if (event.key === Qt.Key_K) {
                win.backend.karaokeWanted = !win.backend.karaokeWanted;
                event.accepted = true;
            } else if (event.key === Qt.Key_R && (event.modifiers & Qt.ShiftModifier)) {
                win.startClipRecording();
                event.accepted = true;
            } else if (event.key === Qt.Key_N) {
                win.backend.nextTrack();
                event.accepted = true;
            } else if (event.key === Qt.Key_P) {
                win.backend.previousTrack();
                event.accepted = true;
            } else if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) {
                win.setFontScale(win.cinemaFontScale + 0.1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Minus || event.key === Qt.Key_Underscore) {
                win.setFontScale(win.cinemaFontScale - 0.1);
                event.accepted = true;
            } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_6 && win.stemsAvailable) {
                const idx = event.key - Qt.Key_1;
                if (idx < win.stemDefs.length) {
                    win.backend.toggleStem(win.stemDefs[idx].key);
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_0) {
                if (win.stemsAvailable) {
                    win.backend.setStemPreset("full");
                } else {
                    win.setFontScale(1.0);
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_F11 || event.key === Qt.Key_Q) {
                win.closeCinema();
                event.accepted = true;
            }
        }

        // Track mouse movement across the whole cinema view to reveal controls
        HoverHandler {
            onPointChanged: win.pointerMoved(point.scenePosition)
            // Hide the mouse pointer while idle; it returns on movement.
            cursorShape: (win.controlsActive || themePopup.visible || win.syncOpen) ? Qt.ArrowCursor : Qt.BlankCursor
        }

        Loader {
            id: themeLoader
            anchors.fill: parent
            sourceComponent: win.activeTheme.component
        }

        // REC indicator kept outside themeLoader so grabToImage excludes it from clips.
        Rectangle {
            id: clipRecPill
            z: 30
            visible: win.clipRecording
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.topMargin: 20
            anchors.leftMargin: 24
            width: clipRecRow.implicitWidth + 22
            height: 30
            radius: 15
            color: Qt.rgba(0.06, 0.07, 0.10, 0.85)
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.18)

            Row {
                id: clipRecRow
                anchors.centerIn: parent
                spacing: 7

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 9
                    height: 9
                    radius: 5
                    color: win.clipMuxing ? "#f5a623" : "#ff3b30"
                    SequentialAnimation on opacity {
                        running: win.clipRecording && !win.clipMuxing
                        loops: Animation.Infinite
                        onRunningChanged: if (!running) parent.opacity = 1.0
                        NumberAnimation { to: 0.25; duration: 550; easing.type: Easing.InOutSine }
                        NumberAnimation { to: 1.0; duration: 550; easing.type: Easing.InOutSine }
                    }
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: win.clipMuxing
                        ? i18n("SAVING…")
                        : i18n("REC %1s", Math.max(0, 15 - win.clipElapsedSec))
                    color: "#ffffff"
                    font.family: "Noto Sans"
                    font.pixelSize: 12
                    font.weight: Font.Bold
                }
            }
        }

        // Full-screen cursor area above the theme (below every control): the
        // HoverHandler alone misses spots covered by theme items, leaving the
        // pointer visible after the controls fade. Clicks pass through to the
        // theme below; interactive controls above set their own cursor shapes.
        MouseArea {
            anchors.fill: parent
            z: 4
            acceptedButtons: Qt.NoButton
            hoverEnabled: true
            propagateComposedEvents: true
            cursorShape: (win.controlsActive || themePopup.visible || win.syncOpen)
                ? Qt.ArrowCursor : Qt.BlankCursor
        }

        // While the timing panel is open, the mouse wheel anywhere nudges the lyric timing (up:
        // lyrics earlier, down: later; Shift fine 10 ms, Ctrl coarse 250 ms). Otherwise the wheel
        // belongs to the theme, e.g. to scroll through the lyrics. NoButton lets clicks through.
        MouseArea {
            anchors.fill: parent
            z: 5
            enabled: win.syncOpen
            acceptedButtons: Qt.NoButton
            onWheel: function(wheel) {
                win.wheelNudge(wheel);
                wheel.accepted = true;
            }
        }

        SyncPanel {
            id: syncPanel
            backend: win.backend
            z: 20
            width: Math.min(implicitWidth, win.width - 48)
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: win.syncOpen ? 28 : -height
            opacity: win.syncOpen ? 1 : 0
            visible: opacity > 0.01
            Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
            Behavior on anchors.bottomMargin { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
            onCloseRequested: win.closeSync()
            onInteracted: win.syncInteracted()
        }

        // Live 4-stem mixer deck (visible only while Demucs separation is running).
        // Anchored bottom-center; lifts above SyncPanel when that opens so they never overlap.
        Rectangle {
            id: stemDeck
            z: 18
            width: Math.min(stemDeckContent.implicitWidth + 32, Math.max(280, win.width - 48))
            height: stemDeckContent.implicitHeight + 22
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: win.syncOpen ? (syncPanel.height + 44) : 24
            radius: 18
            color: win.lightBackdrop ? Qt.rgba(1, 1, 1, 0.78) : Qt.rgba(0.04, 0.05, 0.08, 0.80)
            border.width: 1
            border.color: win.chipFill(0.16)
            opacity: win.stemsAvailable && (win.controlsActive || themePopup.visible || win.stemDeckActiveDrags > 0) ? 0.94 : 0.0
            visible: win.stemsAvailable && opacity > 0.01
            clip: true

            Behavior on opacity { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
            Behavior on anchors.bottomMargin { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

            // Absorb clicks inside the deck so empty gaps don't fall through to lyrics.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                cursorShape: win.controlsActive ? Qt.ArrowCursor : Qt.BlankCursor
                onPressed: win.wakeControls()
            }

            Column {
                id: stemDeckContent
                anchors.centerIn: parent
                spacing: 10

                Row {
                    id: stemSlidersRow
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 16

                    Repeater {
                        model: win.stemDefs

                        delegate: Column {
                            id: stemItem
                            required property var modelData

                            readonly property real gainValue: win.stemGain(modelData.key)
                            readonly property real levelNorm: win.stemLevel(modelData.key)
                            readonly property bool muted: gainValue < 0.01

                            width: win.stemDefs.length > 4 ? 92 : 112
                            spacing: 4

                            Item {
                                width: parent.width
                                height: 18

                                Row {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 4

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: stemItem.modelData.label
                                        color: stemItem.muted ? win.chipFill(0.50) : win.chipInk
                                        font.family: "Noto Sans"
                                        font.pixelSize: 12
                                        font.weight: Font.DemiBold
                                    }

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: stemItem.modelData.hotkey
                                        color: win.chipFill(0.45)
                                        font.family: "Noto Sans"
                                        font.pixelSize: 10
                                        font.weight: Font.DemiBold
                                    }
                                }

                                Text {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: Math.round(stemItem.gainValue * 100) + "%"
                                    color: stemItem.muted ? win.chipFill(0.45) : win.chipFill(0.80)
                                    font.family: "Noto Sans"
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                                    onClicked: {
                                        win.wakeControls();
                                        win.backend.toggleStem(stemItem.modelData.key);
                                    }
                                }
                            }

                            // Delayed live RMS level bar aligned to speaker output.
                            Rectangle {
                                width: parent.width
                                height: 4
                                radius: 2
                                color: win.chipFill(0.14)

                                Rectangle {
                                    width: parent.width * stemItem.levelNorm
                                    height: parent.height
                                    radius: 2
                                    color: stemItem.muted ? win.chipFill(0.32) : win.chipInk
                                    Behavior on width { NumberAnimation { duration: 90; easing.type: Easing.OutQuad } }
                                }
                            }

                            Slider {
                                id: stemSlider
                                width: parent.width
                                height: 22
                                from: 0.0
                                to: 1.5
                                stepSize: 0.05
                                snapMode: Slider.SnapAlways
                                hoverEnabled: true

                                Binding {
                                    target: stemSlider
                                    property: "value"
                                    value: Math.min(1.5, stemItem.gainValue)
                                    when: !stemSlider.pressed
                                }

                                onMoved: {
                                    win.wakeControls();
                                    win.backend.setStemGain(stemItem.modelData.key, value);
                                }
                                onPressedChanged: {
                                    if (pressed) {
                                        win.stemDeckActiveDrags += 1;
                                        win.wakeControls();
                                    } else {
                                        win.stemDeckActiveDrags = Math.max(0, win.stemDeckActiveDrags - 1);
                                        win.wakeControls();
                                    }
                                }

                                background: Rectangle {
                                    x: stemSlider.leftPadding
                                    y: stemSlider.topPadding + stemSlider.availableHeight / 2 - height / 2
                                    width: stemSlider.availableWidth
                                    height: 4
                                    radius: 2
                                    color: win.chipFill(0.16)

                                    Rectangle {
                                        width: stemSlider.visualPosition * parent.width
                                        height: parent.height
                                        radius: 2
                                        color: stemItem.muted ? win.chipFill(0.35) : win.chipInk
                                    }
                                }

                                handle: Rectangle {
                                    x: stemSlider.leftPadding + stemSlider.visualPosition * (stemSlider.availableWidth - width)
                                    y: stemSlider.topPadding + stemSlider.availableHeight / 2 - height / 2
                                    width: 14
                                    height: 14
                                    radius: 7
                                    color: win.chipInk
                                    scale: stemSlider.pressed ? 1.15 : (stemSlider.hovered ? 1.06 : 1.0)
                                    Behavior on scale { NumberAnimation { duration: 100 } }
                                }
                            }
                        }
                    }
                }

                Row {
                    id: stemPresetsRow
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 8

                    Repeater {
                        model: win.stemPresets

                        delegate: Rectangle {
                            id: presetChip
                            required property var modelData

                            readonly property bool active: win.stemPresetMatches(modelData.gains)

                            width: presetText.implicitWidth + 20
                            height: 28
                            radius: 14
                            color: win.chipFill(active ? 0.30 : (presetMouse.containsMouse ? 0.22 : 0.12))
                            border.width: 1
                            border.color: win.chipFill(active ? 0.42 : 0.16)
                            Behavior on color { ColorAnimation { duration: 120 } }

                            Text {
                                id: presetText
                                anchors.centerIn: parent
                                text: presetChip.modelData.label
                                color: win.chipInk
                                font.family: "Noto Sans"
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                            }

                            MouseArea {
                                id: presetMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                                onClicked: {
                                    win.wakeControls();
                                    win.backend.setStemPreset(presetChip.modelData.id);
                                }
                            }
                        }
                    }
                }
            }
        }

        // Top-right floating controls, shared by all themes: theme picker,
        // retry sync, exit cinema. Fade out when the mouse is idle; they
        // reappear on any mouse movement (see HoverHandler above).
        Row {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: 20
            anchors.rightMargin: 24
            spacing: 10
            z: 10
            // Fade out after a few idle seconds even if the pointer is parked
            // over the row; moving the mouse wakes them again (see the
            // HoverHandler on keyRoot). The theme popup keeps them up while open.
            opacity: (win.controlsActive || themePopup.visible) ? 0.94 : 0.0
            visible: opacity > 0.01
            Behavior on opacity { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }

            // Theme picker button (shows the active theme, opens the list)
            Rectangle {
                id: themeButton

                width: themeButtonRow.implicitWidth + 20
                height: 34
                radius: 17
                color: win.chipFill(themeMouse.containsMouse || themePopup.visible ? 0.24 : 0.12)
                border.width: 1
                border.color: win.chipFill(0.16)
                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: themeButtonRow
                    anchors.centerIn: parent
                    spacing: 6

                    Kirigami.Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 16
                        height: 16
                        source: "preferences-desktop-theme-symbolic"
                        color: win.chipInk
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: win.activeTheme.label
                        color: win.chipInk
                        font.family: "Noto Sans"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }

                    Kirigami.Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 12
                        height: 12
                        source: "go-down-symbolic"
                        color: win.chipInk
                        opacity: 0.75
                    }
                }

                MouseArea {
                    id: themeMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        if (themePopup.visible) {
                            themePopup.close();
                        } else {
                            themePopup.open();
                        }
                    }
                }
                ToolTip.visible: themeMouse.containsMouse
                ToolTip.text: i18n("Full-screen theme")
                ToolTip.delay: 300

                // Theme list, dropped below the button and right-aligned to it
                Popup {
                    id: themePopup

                    width: 232
                    x: themeButton.width - width
                    y: themeButton.height + 8
                    modal: true
                    focus: true
                    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
                    padding: 6

                    background: Rectangle {
                        radius: 12
                        color: Qt.rgba(0.04, 0.05, 0.07, 0.94)
                        border.width: 1
                        border.color: Qt.rgba(1, 1, 1, 0.16)
                    }

                    Column {
                        width: parent.width
                        spacing: 2

                        Repeater {
                            model: win.themes

                            delegate: Rectangle {
                                id: themeDelegate

                                required property var modelData

                                readonly property bool checked: win.activeTheme.value === modelData.value

                                width: parent.width
                                height: 44
                                radius: 8
                                color: themeDelegateMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.12) : "transparent"
                                Behavior on color { ColorAnimation { duration: 100 } }

                                Column {
                                    anchors.left: parent.left
                                    anchors.leftMargin: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 1

                                    Text {
                                        text: themeDelegate.modelData.label
                                        color: "#ffffff"
                                        font.family: "Noto Sans"
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                    }

                                    Text {
                                        text: themeDelegate.modelData.sublabel
                                        color: Qt.rgba(1, 1, 1, 0.55)
                                        font.family: "Noto Sans"
                                        font.pixelSize: 10
                                    }
                                }

                                Kirigami.Icon {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 16
                                    height: 16
                                    visible: themeDelegate.checked
                                    source: "checkmark-symbolic"
                                    color: "#ffffff"
                                }

                                MouseArea {
                                    id: themeDelegateMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                                    onClicked: {
                                        win.setTheme(themeDelegate.modelData.value);
                                        themePopup.close();
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Lyric timing (offset) panel
            Rectangle {
                width: syncChipRow.implicitWidth + 20
                height: 34
                radius: 17
                color: win.chipFill(syncChipMouse.containsMouse || win.syncOpen ? 0.24 : 0.12)
                border.width: 1
                border.color: win.chipFill(0.16)
                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: syncChipRow
                    anchors.centerIn: parent
                    spacing: 6

                    Kirigami.Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 16
                        height: 16
                        source: "chronometer"
                        color: win.chipInk
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: win.backend.trackOffsetMs !== 0
                            ? i18n("Timing %1", win.backend.formatOffset(win.backend.offsetMs))
                            : i18n("Timing")
                        color: win.chipInk
                        font.family: "Noto Sans"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }
                }

                MouseArea {
                    id: syncChipMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        if (win.syncOpen && win.syncPinned) {
                            win.closeSync();
                        } else {
                            win.openSync(true);
                        }
                    }
                }

                ToolTip.visible: syncChipMouse.containsMouse
                ToolTip.text: i18n("Lyric timing (O)")
                ToolTip.delay: 300
            }

            // Karaoke (vocals out)
            Rectangle {
                width: karaokeChipRow.implicitWidth + 20
                height: 34
                radius: 17
                color: win.chipFill(karaokeChipMouse.containsMouse || win.backend.karaokeWanted ? 0.24 : 0.12)
                border.width: 1
                border.color: win.backend.karaokeState === "error" ? Qt.rgba(1, 0.45, 0.4, 0.7) : win.chipFill(0.16)
                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: karaokeChipRow
                    anchors.centerIn: parent
                    spacing: 6

                    Kirigami.Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 16
                        height: 16
                        source: "audio-input-microphone-symbolic"
                        color: win.chipInk
                        SequentialAnimation on opacity {
                            running: win.backend.karaokeState === "loading" || win.backend.karaokeState === "waiting"
                            loops: Animation.Infinite
                            onRunningChanged: if (!running) parent.opacity = 1
                            NumberAnimation { to: 0.3; duration: 600; easing.type: Easing.InOutSine }
                            NumberAnimation { to: 1.0; duration: 600; easing.type: Easing.InOutSine }
                        }
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: win.backend.karaokeState === "running" ? i18n("Karaoke on") : i18n("Karaoke")
                        color: win.chipInk
                        font.family: "Noto Sans"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }
                }

                MouseArea {
                    id: karaokeChipMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        win.backend.karaokeWanted = !win.backend.karaokeWanted;
                    }
                }

                ToolTip.visible: karaokeChipMouse.containsMouse
                ToolTip.text: win.backend.karaokeTip + " (K)"
                ToolTip.delay: 300
            }

            // Clip recorder (Shift+R): red dot blinks while recording/muxing
            Rectangle {
                width: 34
                height: 34
                radius: 17
                color: win.chipFill(clipBtnMouse.containsMouse ? 0.22 : 0.10)
                border.width: 1
                border.color: win.clipRecording ? "#e04848" : win.chipFill(0.14)
                Behavior on color { ColorAnimation { duration: 120 } }

                Rectangle {
                    anchors.centerIn: parent
                    width: 13
                    height: 13
                    radius: 6.5
                    color: "#e04848"
                    opacity: win.clipRecording ? 1 : 0.55
                    SequentialAnimation on opacity {
                        running: win.clipRecording
                        loops: Animation.Infinite
                        onRunningChanged: if (!running) parent.opacity = 1
                        NumberAnimation { to: 0.3; duration: 500; easing.type: Easing.InOutSine }
                        NumberAnimation { to: 1.0; duration: 500; easing.type: Easing.InOutSine }
                    }
                }

                MouseArea {
                    id: clipBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        if (win.clipRecording) {
                            win.stopClipRecording();
                        } else {
                            win.startClipRecording();
                        }
                    }
                }

                ToolTip.visible: clipBtnMouse.containsMouse
                ToolTip.text: win.clipRecording ? i18n("Stop clip") : i18n("Record 15s clip (Shift+R)")
                ToolTip.delay: 300
            }

            // Melody ribbon toggle (lookahead pitch preview while karaoke runs)
            Rectangle {
                width: 34
                height: 34
                radius: 17
                color: win.chipFill(ribbonBtnMouse.containsMouse ? 0.22 : 0.10)
                border.width: 1
                border.color: win.chipFill(0.14)
                opacity: win.backend.pitchRibbonOn === false ? 0.45 : 1.0
                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on opacity { NumberAnimation { duration: 150 } }

                Text {
                    anchors.centerIn: parent
                    text: "♪"
                    color: win.chipInk
                    font.family: "Noto Sans"
                    font.pixelSize: 17
                    font.weight: Font.Bold
                }

                MouseArea {
                    id: ribbonBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        win.backend.pitchRibbonOn = win.backend.pitchRibbonOn === false;
                    }
                }

                ToolTip.visible: ribbonBtnMouse.containsMouse
                ToolTip.text: i18n("Melody ribbon (karaoke lookahead)")
                ToolTip.delay: 300
            }

            // Translation / romanization toggle
            Rectangle {
                width: 34
                height: 34
                radius: 17
                color: win.chipFill(transBtnMouse.containsMouse ? 0.22 : 0.10)
                border.width: 1
                border.color: win.chipFill(0.14)
                opacity: win.backend.showTranslation === false ? 0.45 : 1.0
                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on opacity { NumberAnimation { duration: 150 } }

                Text {
                    anchors.centerIn: parent
                    text: "Tr"
                    color: win.chipInk
                    font.family: "Noto Sans"
                    font.pixelSize: 13
                    font.weight: Font.Bold
                }

                MouseArea {
                    id: transBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        win.backend.showTranslation = win.backend.showTranslation === false;
                    }
                }

                ToolTip.visible: transBtnMouse.containsMouse
                ToolTip.text: i18n("Translation / romanization")
                ToolTip.delay: 300
            }

            // Retry sync
            Rectangle {
                width: 34
                height: 34
                radius: 17
                color: win.chipFill(topRetryMouse.containsMouse ? 0.22 : 0.10)
                border.width: 1
                border.color: win.chipFill(0.14)
                Behavior on color { ColorAnimation { duration: 120 } }

                Kirigami.Icon {
                    id: topRetryIcon
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: "view-refresh"
                    color: win.chipInk
                    RotationAnimator on rotation {
                        from: 0
                        to: 360
                        duration: 900
                        loops: Animation.Infinite
                        running: win.visible && (win.backend.retrying || win.backend.alt === "getting")
                        onRunningChanged: {
                            if (!running) {
                                topRetryIcon.rotation = 0;
                            }
                        }
                    }
                }

                MouseArea {
                    id: topRetryMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: {
                        win.wakeControls();
                        win.backend.retrySync();
                    }
                }

                ToolTip.visible: topRetryMouse.containsMouse
                ToolTip.text: win.backend.lines.length > 0 ? i18n("Wrong lyrics? Try another source") : i18n("Retry lyric sync")
                ToolTip.delay: 300
            }

            // Exit cinema
            Rectangle {
                width: exitRow.implicitWidth + 20
                height: 34
                radius: 17
                color: win.chipFill(exitMouse.containsMouse ? 0.24 : 0.12)
                border.width: 1
                border.color: win.chipFill(0.16)
                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: exitRow
                    anchors.centerIn: parent
                    spacing: 6

                    Kirigami.Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 16
                        height: 16
                        source: "view-restore"
                        color: win.chipInk
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: i18n("Exit (Esc)")
                        color: win.chipInk
                        font.family: "Noto Sans"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }
                }

                MouseArea {
                    id: exitMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: win.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                    onClicked: win.closeCinema()
                }
            }
        }

        Component {
            id: classicThemeComponent

            ClassicCinemaTheme {
                anchors.fill: parent
                backend: win.backend
                controlsActive: win.controlsActive
                inInterlude: win.inInterlude
                fontScale: win.cinemaFontScale
                minFontScale: win.minFontScale
                maxFontScale: win.maxFontScale
                onFontScaleRequested: function(scale) { win.setFontScale(scale); }
                onCloseRequested: win.closeCinema()
                onWakeRequested: win.wakeControls()
            }
        }

        Component {
            id: minimalThemeComponent

            MinimalCinemaTheme {
                anchors.fill: parent
                backend: win.backend
                controlsActive: win.controlsActive
                inInterlude: win.inInterlude
                onCloseRequested: win.closeCinema()
                onWakeRequested: win.wakeControls()
            }
        }

        Component {
            id: chalkThemeComponent

            ChalkCinemaTheme {
                anchors.fill: parent
                backend: win.backend
                controlsActive: win.controlsActive
                inInterlude: win.inInterlude
                onCloseRequested: win.closeCinema()
                onWakeRequested: win.wakeControls()
            }
        }

        Component {
            id: wordThemeComponent

            WordCinemaTheme {
                anchors.fill: parent
                backend: win.backend
                controlsActive: win.controlsActive
                inInterlude: win.inInterlude
                onCloseRequested: win.closeCinema()
                onWakeRequested: win.wakeControls()
            }
        }
    }
}
