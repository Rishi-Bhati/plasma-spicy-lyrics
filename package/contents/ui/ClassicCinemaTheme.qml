import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami

// Classic full-screen theme: blurred album-art backdrop, album cover + transport
// on the left, scrolling word-by-word lyric sheet on the right.
Item {
    id: root

    required property var backend
    property bool controlsActive: true
    property bool showTranslation: true
    property bool inInterlude: false
    property bool autoFollow: true

    // Inline guitar chords (owned by CinemaWindow; aligned once per song/version/transpose).
    property bool chordsEnabled: false
    property var chordsByLine: []
    property real chordsScale: 1.0
    readonly property int chordFontSize: Math.round(Math.max(12, Math.min(38, root.lyricFontSize * 0.44)) * root.chordsScale)

    // Lyric text size, 1.0 = default. Owned by the window (saved in the widget settings).
    property real fontScale: 1.0
    property real minFontScale: 0.6
    property real maxFontScale: 2.0
    // Spicy Lyrics cinema size: about 3.1% of the screen width (59 px at 1920), 100% = that
    // Any line sung by the second singer: lines of both sides then keep clear of each other
    readonly property bool hasDuet: (backend.lines || []).some(l => !!l.opposite)
    readonly property int lyricFontSize: Math.round(Math.max(28, Math.min(72, width * 0.031)) * fontScale)

    signal closeRequested()
    signal wakeRequested()
    signal fontScaleRequested(real scale)

    onFontScaleChanged: {
        sizeToast.show();
        Qt.callLater(scrollToActive);
    }

    function wakeControls() {
        wakeRequested();
    }

    function closeCinema() {
        closeRequested();
    }

    // Seconds of music so far. Turns the backdrop along with the lyric clock, so that it does not
    // keep the screen redrawing on its own.
    property real turned: 0
    property double turnedAt: 0

    // Subtle live stem reactivity (inactive / zero when Demucs stems are off or absent).
    readonly property bool stemsActive: Boolean(root.backend && root.backend.stemsAvailable)
    readonly property real targetBassEnergy: (stemsActive && root.backend.stemEnergy)
        ? Math.max(0, Number(root.backend.stemEnergy.bass) || 0) : 0
    readonly property real targetVocalEnergy: (stemsActive && root.backend.stemEnergy)
        ? Math.max(0, Number(root.backend.stemEnergy.vocals) || 0) : 0
    property real smoothBass: targetBassEnergy
    property real smoothVocal: targetVocalEnergy
    Behavior on smoothBass { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
    Behavior on smoothVocal { NumberAnimation { duration: 130; easing.type: Easing.OutCubic } }

    function scrollToActive() {
        if (!autoFollow || backend.lines.length === 0) {
            return;
        }
        wheelScroller.stop();
        cinemaLyricsList.currentIndex = Math.max(0, backend.activeLineIndex);
    }

    Component.onCompleted: {
        wakeControls();
        Qt.callLater(scrollToActive);
    }

    Connections {
        target: root.backend
        function onDisplayPosNsChanged() {
            const now = Date.now();
            if (root.backend.clockRunning) {
                root.turned += Math.max(0, Math.min(300, now - root.turnedAt)) / 1000;
            }
            root.turnedAt = now;
        }
        function onActiveLineIndexChanged() {
            root.scrollToActive();
        }
        function onLinesChanged() {
            root.autoFollow = true;
            Qt.callLater(root.scrollToActive);
        }
    }

    Timer {
        id: resumeSyncTimer
        // Spicy Lyrics: follow the song again 0.75 s after the last scroll, but only if the line
        // being sung is still on screen. Scrolled away from it, the Resume Sync pill brings it back.
        interval: 750
        repeat: false
        onTriggered: {
            if (cinemaLyricsList.gliding || cinemaLyricsList.moving) {
                restart();
            } else if (cinemaLyricsList.activeInView()) {
                root.autoFollow = true;
                root.scrollToActive();
            }
        }
    }

    readonly property string uiFont: "Noto Sans"
    // Pointer shape for clickable things: hidden like the rest of the cursor while idle
    readonly property int pointer: controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor

    // Vivid album-art backdrop in the spirit of Spicy Lyrics: the cover, blurred and pushed to
    // rich saturation, fills the whole screen and slowly swirls; it is only lightly darkened.
    Item {
        id: ambientBackdrop
        anchors.fill: parent
        clip: true

        readonly property bool hasArt: root.backend.coverUrl !== "" && artSource.status === Image.Ready
        readonly property real diag: Math.sqrt(width * width + height * height)

        Rectangle {
            anchors.fill: parent
            color: "#121216"
        }

        Image {
            id: artSource
            width: 128
            height: 128
            source: root.backend.coverUrl
            sourceSize: Qt.size(128, 128)
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            visible: false
        }

        // Blurred and graded once at thumbnail size; what moves on screen are plain textures.
        Item {
            id: thumb
            width: artSource.width + 2 * graded.blurMax
            height: width
            visible: false
            layer.enabled: true
            layer.smooth: true
            MultiEffect {
                id: graded
                anchors.centerIn: parent
                width: artSource.width
                height: artSource.height
                source: artSource
                blurEnabled: true
                blur: 1.0
                blurMax: 32
                saturation: 1.0
                contrast: 0.15
                brightness: -0.02
            }
        }

        // A second saturation pass: one MultiEffect tops out near 2x, Spicy Lyrics uses 2.5x.
        Item {
            id: vivid
            width: thumb.width
            height: thumb.height
            visible: false
            layer.enabled: true
            layer.smooth: true
            MultiEffect {
                anchors.fill: parent
                source: thumb
                saturation: 0.55
            }
        }

        component Swirl: ShaderEffectSource {
            property real span: 1.0         // relative to the screen diagonal
            property real secondsPerTurn: 60 // negative = the other way round
            property real dx: 0
            property real dy: 0
            sourceItem: vivid
            smooth: true
            width: ambientBackdrop.diag * span
            height: width
            x: (ambientBackdrop.width - width) / 2 + ambientBackdrop.width * dx
            y: (ambientBackdrop.height - height) / 2 + ambientBackdrop.height * dy
            rotation: root.turned / secondsPerTurn * 360
            // Subtle bass breathing, strictly capped at +4%.
            scale: 1.0 + Math.min(0.04, Math.max(0, root.smoothBass) * 0.22)
            visible: ambientBackdrop.hasArt
            Behavior on opacity { NumberAnimation { duration: 900 } }
        }

        // Solid base: the soft rim of the blurred thumbnail stays off screen.
        Swirl { span: 2.6; secondsPerTurn: 140 }
        Swirl { span: 1.25; secondsPerTurn: -70; dx: -0.22; dy: -0.18; opacity: 0.9 }
        Swirl { span: 1.05; secondsPerTurn: 52; dx: 0.26; dy: 0.22; opacity: 0.8 }
        Swirl { span: 0.8; secondsPerTurn: -38; dx: 0.05; dy: -0.05; opacity: 0.55 }

        // Light grade for legibility (Spicy Lyrics uses brightness 0.65, no heavy vignette)
        Rectangle {
            anchors.fill: parent
            color: Qt.rgba(0, 0, 0, ambientBackdrop.hasArt ? 0.24 : 0.0)
        }
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: Qt.rgba(0, 0, 0, 0.10) }
                GradientStop { position: 0.5; color: "transparent" }
                GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.06) }
            }
        }
    }

    FontMetrics {
        id: chordMeasure
        font.family: root.uiFont
        font.pixelSize: root.chordFontSize
        font.weight: Font.Bold
    }

    // Main split stage: cover + track info on the left, lyrics on the right
    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Math.round(parent.width * 0.07)
        anchors.rightMargin: Math.round(parent.width * 0.04)
        anchors.topMargin: 0
        anchors.bottomMargin: 0
        spacing: Math.round(parent.width * 0.05)

        // Left column: cover, progress, title / artist, transport (shown with the controls)
        Item {
            id: leftCol
            Layout.preferredWidth: Math.round(Math.min(root.width * 0.34, root.height * 0.62))
            Layout.fillHeight: true

            ColumnLayout {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 0

                Item {
                    id: coverBox
                    readonly property real artSize: Math.min(leftCol.width, Math.round(root.height * 0.5))
                    Layout.preferredWidth: artSize
                    Layout.preferredHeight: artSize
                    Layout.alignment: Qt.AlignHCenter

                    Image {
                        id: coverImg
                        anchors.fill: parent
                        source: root.backend.coverUrl
                        sourceSize: Qt.size(640, 640)
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        visible: false
                    }

                    Rectangle {
                        id: coverMask
                        anchors.fill: parent
                        radius: Math.round(coverBox.artSize * 0.025)
                        visible: false
                        layer.enabled: true
                    }

                    MultiEffect {
                        anchors.fill: coverRendered
                        source: coverRendered
                        visible: root.backend.coverUrl !== ""
                        shadowEnabled: true
                        shadowColor: Qt.rgba(0, 0, 0, 0.55)
                        shadowBlur: 1.0
                        shadowVerticalOffset: 14
                    }

                    MultiEffect {
                        id: coverRendered
                        anchors.fill: parent
                        source: coverImg
                        visible: root.backend.coverUrl !== ""
                        maskEnabled: true
                        maskSource: coverMask
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: coverMask.radius
                        visible: root.backend.coverUrl === ""
                        color: Qt.rgba(1, 1, 1, 0.08)
                        border.width: 1
                        border.color: Qt.rgba(1, 1, 1, 0.12)
                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 64
                            height: 64
                            source: "folder-music-symbolic"
                            color: Qt.rgba(1, 1, 1, 0.65)
                        }
                    }
                }

                // Progress: time | bar | time, the width of the cover
                RowLayout {
                    Layout.preferredWidth: coverBox.artSize
                    Layout.maximumWidth: coverBox.artSize
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: Math.round(root.height * 0.022)
                    spacing: 12

                    Text {
                        color: Qt.rgba(1, 1, 1, 0.75)
                        font.family: root.uiFont
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        text: root.backend.formatTimeNs(root.backend.audioPosNs)
                    }

                    Item {
                        id: cinemaSeekBar
                        Layout.fillWidth: true
                        height: 18

                        readonly property real ratio: root.backend.lengthNs > 0
                            ? Math.max(0, Math.min(1, root.backend.audioPosNs / root.backend.lengthNs))
                            : 0

                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: seekMouse.containsMouse ? 8 : 5
                            radius: height / 2
                            color: Qt.rgba(1, 1, 1, 0.25)
                            Behavior on height { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }

                            Rectangle {
                                width: parent.width * cinemaSeekBar.ratio
                                height: parent.height
                                radius: parent.radius
                                color: "#ffffff"
                            }
                        }

                        MouseArea {
                            id: seekMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: root.backend.lengthNs > 0
                            cursorShape: root.pointer
                            onClicked: function(mouse) {
                                root.wakeControls();
                                const frac = Math.max(0, Math.min(1, mouse.x / width));
                                root.backend.seekToSeconds((root.backend.lengthNs / 1000000000) * frac);
                            }
                        }
                    }

                    Text {
                        color: Qt.rgba(1, 1, 1, 0.75)
                        font.family: root.uiFont
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        text: root.backend.formatTimeNs(root.backend.lengthNs)
                    }
                }

                Text {
                    Layout.preferredWidth: coverBox.artSize
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: Math.round(root.height * 0.022)
                    horizontalAlignment: Text.AlignHCenter
                    text: root.backend.title !== "" ? root.backend.title : i18n("No active music")
                    textFormat: Text.PlainText
                    color: "#ffffff"
                    font.family: root.uiFont
                    font.pixelSize: Math.max(20, Math.min(34, Math.round(root.height * 0.032)))
                    font.weight: Font.Bold
                                        wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }

                Text {
                    Layout.preferredWidth: coverBox.artSize
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 4
                    horizontalAlignment: Text.AlignHCenter
                    visible: root.backend.artistsDisplay !== ""
                    text: root.backend.artistsDisplay
                    textFormat: Text.PlainText
                    color: Qt.rgba(1, 1, 1, 0.72)
                    font.family: root.uiFont
                    font.pixelSize: Math.max(15, Math.min(22, Math.round(root.height * 0.021)))
                    font.weight: Font.Medium
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }

                // Transport + lyric source, visible while the controls are awake
                Item {
                    Layout.preferredWidth: coverBox.artSize
                    Layout.preferredHeight: 92
                    Layout.alignment: Qt.AlignHCenter
                    opacity: (root.controlsActive || transportHover.hovered) ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }

                    HoverHandler { id: transportHover }

                    Row {
                        id: transportRow
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.topMargin: 14
                        spacing: 26

                        component TransportButton: Item {
                            id: tb
                            property string icon
                            signal activated()
                            width: 40
                            height: 40
                            anchors.verticalCenter: parent.verticalCenter
                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 24
                                height: 24
                                source: tb.icon
                                color: tbMouse.containsMouse ? "#ffffff" : Qt.rgba(1, 1, 1, 0.82)
                            }
                            MouseArea {
                                id: tbMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: root.pointer
                                onClicked: {
                                    root.wakeControls();
                                    tb.activated();
                                }
                            }
                        }

                        TransportButton {
                            icon: "media-skip-backward"
                            onActivated: root.backend.previousTrack()
                        }

                        Rectangle {
                            width: 52
                            height: 52
                            radius: 26
                            color: Qt.rgba(1, 1, 1, playMouse.containsMouse ? 1.0 : 0.92)
                            scale: playMouse.pressed ? 0.94 : 1.0
                            Behavior on scale { NumberAnimation { duration: 120 } }

                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 24
                                height: 24
                                source: root.backend.isPlaying ? "media-playback-pause" : "media-playback-start"
                                color: "#0b0b0f"
                            }

                            MouseArea {
                                id: playMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: root.pointer
                                onClicked: {
                                    root.wakeControls();
                                    root.backend.playPause();
                                }
                            }
                        }

                        TransportButton {
                            icon: "media-skip-forward"
                            onActivated: root.backend.nextTrack()
                        }
                    }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: transportRow.bottom
                        anchors.topMargin: 10
                        font.family: root.uiFont
                        font.pixelSize: 10
                        font.weight: Font.Bold
                        font.letterSpacing: 1.0
                        color: (root.backend.offline && root.backend.lines.length === 0) ? "#fca5a5" : Qt.rgba(1, 1, 1, 0.55)
                        text: {
                            if (!root.backend.hasTrack) {
                                return root.backend.spotifyAuthNeeded ? "AUTH" : "";
                            }
                            if (root.backend.retrying || root.backend.alt === "getting") return "SYNCING";
                            if (root.backend.lines.length === 0) {
                                if (root.backend.offline) return "OFFLINE";
                                if (root.backend.alt === "no_lyric") return "NO LYRICS";
                            }
                            let mode = root.backend.hasWordSync ? "WORD" : "LINE";
                            if (root.backend.fromStore) mode = "SAVED • " + mode;
                            if (root.backend.offline) mode = "OFFLINE • " + mode;
                            return root.backend.activeSource === "spotify" ? ("SPOTIFY • " + mode) : mode;
                        }
                    }
                }
            }
        }

        // Right Column: Spacious Synced Lyrics Sheet with Smooth Top/Bottom Fade
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            Item {
                id: cinemaFadeMask
                anchors.fill: cinemaLyricsViewport
                visible: false
                layer.enabled: true
                Rectangle {
                    anchors.fill: parent
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "transparent" }
                        GradientStop { position: 0.12; color: "white" }
                        GradientStop { position: 0.86; color: "white" }
                        GradientStop { position: 1.0; color: "transparent" }
                    }
                }
            }

            Item {
                id: cinemaLyricsViewport
                anchors.fill: parent
                visible: root.backend.lines.length > 0
                // Hiding this and showing a copy would also take the mouse away from the list
                layer.enabled: true
                layer.effect: MultiEffect {
                    maskEnabled: true
                    maskSource: cinemaFadeMask
                }

                ListView {
                    id: cinemaLyricsList
                    anchors.fill: parent
                    clip: true
                    spacing: Math.round(root.lyricFontSize * 0.3)
                    model: root.backend.lines
                    boundsBehavior: Flickable.StopAtBounds
                    highlightRangeMode: root.autoFollow ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange
                    preferredHighlightBegin: height * 0.34
                    preferredHighlightEnd: height * 0.46
                    highlightMoveDuration: 520
                    highlightMoveVelocity: -1

                    topMargin: Math.round(height * 0.30)
                    bottomMargin: Math.round(height * 0.45)

                    onMovementStarted: {
                        root.autoFollow = false;
                        resumeSyncTimer.restart();
                    }

                    // Lines are built ahead of time, so scrolling never stops to create them
                    cacheBuffer: Math.max(2000, height * 3)

                    function activeInView() {
                        const it = itemAtIndex(Math.max(0, root.backend.activeLineIndex));
                        return it !== null && it.y + it.height > contentY + height * 0.08
                            && it.y < contentY + height * 0.92;
                    }
                    readonly property bool gliding: wheelScroller.gliding

                    LyricWheelScroller {
                        id: wheelScroller
                        flickable: cinemaLyricsList
                        notchStep: root.lyricFontSize * 2.6
                        touchpadGain: 3.0
                        onScrolled: {
                            root.autoFollow = false;
                            resumeSyncTimer.restart();
                        }
                    }

                    WheelHandler {
                        acceptedDevices: PointerDevice.AllDevices
                        onWheel: function(event) { wheelScroller.wheel(event); }
                    }

                    delegate: Item {
                        id: cinemaLineDelegate
                        required property var modelData
                        required property int index

                        readonly property var line: modelData
                        readonly property bool isActive: index === root.backend.activeLineIndex
                        readonly property bool isPast: root.backend.activeLineIndex >= 0 && index < root.backend.activeLineIndex
                        readonly property int dist: Math.abs(index - Math.max(0, root.backend.activeLineIndex))
                        readonly property bool hovered: cinemaLineMouse.containsMouse
                        readonly property bool hasWords: line.tokens && line.tokens.length > 0
                        readonly property bool hasBg: hasWords && line.bgTokens && line.bgTokens.length > 0
                        readonly property bool hasTrans: hasWords && root.backend.showTranslation !== false && !!(line.roman || line.translation)
                        readonly property string transText: line.roman || line.translation || ""
                        readonly property bool opposite: !!line.opposite
                        // Inline guitar chords mapped to this lyric line (or standalone Intro/Outro progression)
                        readonly property var chordEntry: (root.chordsEnabled && root.chordsByLine && index >= 0 && index < root.chordsByLine.length)
                            ? root.chordsByLine[index] : null
                        readonly property bool hasInlineChords: Boolean(hasWords && chordEntry !== null
                            && chordEntry.kind === "lyric" && chordEntry.chords && chordEntry.chords.length > 0)
                        readonly property bool hasStandChords: Boolean(!hasWords && chordEntry !== null
                            && chordEntry.kind === "chords" && chordEntry.chords && chordEntry.chords.length > 0)
                        readonly property bool hasLeadChords: Boolean(hasWords && chordEntry !== null
                            && chordEntry.leadChords && chordEntry.leadChords.length > 0)
                        readonly property bool hasTailChords: Boolean(hasWords && chordEntry !== null
                            && chordEntry.tailChords && chordEntry.tailChords.length > 0)
                        readonly property string chordSection: (root.chordsEnabled && chordEntry && chordEntry.section)
                            ? String(chordEntry.section) : ""
                        readonly property real chordLaneH: hasInlineChords ? Math.round(root.chordFontSize * 1.42) : 0
                        readonly property real sectionTopH: (chordSection !== "" && hasWords) ? Math.round(root.chordFontSize * 1.05) : 0
                        readonly property real leadStripH: hasLeadChords ? Math.round(root.chordFontSize * 1.85) : 0
                        readonly property real standStripH: hasStandChords ? Math.round(root.chordFontSize * 2.4) : 0
                        readonly property real tailStripH: hasTailChords ? Math.round(root.chordFontSize * 1.9) : 0
                        // In a duet both sides keep clear of the other: lines use 85% of the width
                        readonly property real textWidth: (parent ? cinemaLyricsList.width : 0) * (root.hasDuet ? 0.85 : 1) - 12
                        readonly property real topChordPad: sectionTopH + leadStripH
                        readonly property real bodyHeight: topChordPad
                            + (hasWords ? cinemaLineContent.contentHeight : standStripH)
                            + (hasBg ? bgLine.contentHeight + Math.round(root.lyricFontSize * 0.08) : 0)
                            + (hasTrans ? transLine.implicitHeight + Math.round(root.lyricFontSize * 0.08) : 0)
                            + tailStripH
                            + gapDots.height

                        readonly property var placedChords: {
                            const _ver = cinemaLineContent.layoutVersion;
                            const _fs = root.chordFontSize;
                            const _w = cinemaLineContent.width;
                            if (!hasInlineChords || !chordEntry) {
                                return [];
                            }
                            const toks = line.tokens || [];
                            const nTok = toks.length;
                            if (nTok === 0) {
                                return [];
                            }
                            const rtl = cinemaLineContent.rightToLeft;
                            const chs = chordEntry.chords;
                            const raw = [];
                            for (let i = 0; i < chs.length; i++) {
                                const ch = chs[i];
                                let tokIdx = 0;
                                let frac = 0;
                                if (ch.wordCount && ch.wordCount === nTok) {
                                    tokIdx = Math.max(0, Math.min(nTok - 1, ch.wordIdx));
                                    frac = Math.max(0, Math.min(0.85, Number(ch.wordFrac) || 0));
                                } else if (nTok > 1) {
                                    const pos = (ch.ratio !== undefined ? Number(ch.ratio) : Number(ch.wordRatio || 0)) * (nTok - 1);
                                    tokIdx = Math.max(0, Math.min(nTok - 1, Math.round(pos)));
                                }
                                const rect = cinemaLineContent.tokenRect(tokIdx);
                                if (!rect) {
                                    continue;
                                }
                                const w = Math.max(chordMeasure.advanceWidth(ch.name) + 8, Math.round(root.chordFontSize * 0.95));
                                const x = rtl
                                    ? (rect.x + rect.width - w - Math.max(0, rect.width - w) * frac)
                                    : (rect.x + Math.max(0, rect.width - w * 0.5) * frac);
                                raw.push({
                                    name: ch.name,
                                    x: x,
                                    y: Math.round(rect.y - chordLaneH + 2),
                                    w: w,
                                    tokIdx: tokIdx,
                                    startNs: Number(toks[tokIdx].startNs || 0),
                                    endNs: 1e18,
                                    rowKey: Math.round(rect.y)
                                });
                            }
                            // Prevent adjacent chords on the same wrapped row from overlapping.
                            const rows = {};
                            for (let i = 0; i < raw.length; i++) {
                                const k = raw[i].rowKey;
                                if (!rows[k]) rows[k] = [];
                                rows[k].push(raw[i]);
                            }
                            const gap = Math.max(6, Math.round(root.chordFontSize * 0.32));
                            const out = [];
                            const keys = Object.keys(rows);
                            for (let r = 0; r < keys.length; r++) {
                                const arr = rows[keys[r]];
                                if (rtl) {
                                    arr.sort(function(a, b) { return b.x - a.x; });
                                    let limit = 1e9;
                                    for (let j = 0; j < arr.length; j++) {
                                        if (arr[j].x + arr[j].w > limit) {
                                            arr[j].x = limit - arr[j].w;
                                        }
                                        limit = arr[j].x - gap;
                                        out.push(arr[j]);
                                    }
                                } else {
                                    arr.sort(function(a, b) { return a.x - b.x; });
                                    let cursor = -1e9;
                                    for (let j = 0; j < arr.length; j++) {
                                        if (arr[j].x < cursor) {
                                            arr[j].x = cursor;
                                        }
                                        cursor = arr[j].x + arr[j].w + gap;
                                        out.push(arr[j]);
                                    }
                                }
                            }
                            out.sort(function(a, b) {
                                return a.tokIdx !== b.tokIdx ? a.tokIdx - b.tokIdx : a.x - b.x;
                            });
                            for (let i = 0; i < out.length; i++) {
                                if (i + 1 < out.length) {
                                    out[i].endNs = out[i + 1].startNs;
                                } else {
                                    out[i].endNs = Number(line.nextTimeNs || 1e18);
                                }
                            }
                            return out;
                        }

                        // Spicy Lyrics look: the sung line is crisp and bright; the others fade and
                        // blur with distance, and come into focus under the mouse or while browsing.
                        // (Spicy Lyrics: other lines ~50% white, blur 1.25 px per line away, max 6.8 px)
                        readonly property real targetOpacity: (isActive || hovered) ? 1.0 : (dist <= 4 ? 0.5 : 0.4)
                        readonly property real targetBlur: (isActive || hovered || !root.autoFollow) ? 0.0
                            : Math.min(1.25 * dist, 6.83) / 8

                        // Instrumental gap after this line (or during an empty line, e.g. the intro)
                        readonly property double gapStartNs: hasWords ? line.endNs : line.timeNs
                        readonly property double gapNs: line.nextTimeNs - gapStartNs
                        readonly property bool hasGap: gapNs > 4000000000 && index < root.backend.lines.length - 1
                        readonly property real gapProgress: hasGap
                            ? Math.max(0, Math.min(1, (root.backend.displayPosNs - gapStartNs) / gapNs))
                            : 0
                        readonly property bool inGap: isActive && hasGap
                            && root.backend.displayPosNs > gapStartNs + 300000000
                            && root.backend.displayPosNs < line.nextTimeNs - 250000000

                        width: cinemaLyricsList.width
                        height: bodyHeight + (hasWords ? Math.round(root.lyricFontSize * 0.18) : 0)

                        opacity: targetOpacity
                        scale: isActive ? 1.0 : 0.98
                        transformOrigin: opposite ? Item.Right : Item.Left

                        Behavior on opacity { NumberAnimation { duration: 380; easing.type: Easing.OutCubic } }
                        Behavior on scale { NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }

                        property real blurAmount: targetBlur
                        Behavior on blurAmount { NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }

                        // Spicy Lyrics hover: a soft light pill grows in behind the line
                        Rectangle {
                            readonly property real pad: Math.round(root.lyricFontSize * 0.22)
                            readonly property real inkW: Math.max(cinemaLineContent.contentWidth,
                                cinemaLineDelegate.hasBg ? bgLine.contentWidth : 0)
                            x: lineBody.x + cinemaLineContent.x + (cinemaLineDelegate.opposite
                                ? cinemaLineContent.maxWidth - inkW : 0) - pad
                            y: lineBody.y - pad
                            width: inkW + 2 * pad
                            height: lineBody.height - gapDots.height + 2 * pad
                            visible: cinemaLineDelegate.hasWords
                            radius: 16
                            color: Qt.rgba(1, 1, 1, 0.10)
                            opacity: cinemaLineDelegate.hovered && !cinemaLineDelegate.isActive ? 1 : 0
                            scale: opacity > 0.5 ? 1.0 : 0.92
                            Behavior on opacity { NumberAnimation { duration: 250 } }
                            Behavior on scale { NumberAnimation { duration: 250; easing.type: Easing.OutCubic } }
                        }

                        Item {
                            id: lineBody
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            height: cinemaLineDelegate.bodyHeight

                            layer.enabled: cinemaLineDelegate.blurAmount > 0.01
                            layer.effect: MultiEffect {
                                blurEnabled: true
                                blur: cinemaLineDelegate.blurAmount
                                blurMax: 8
                                autoPaddingEnabled: true
                            }

                            // Section tag when a new chord section starts (e.g. Verse, Chorus, Bridge)
                            Text {
                                visible: cinemaLineDelegate.hasWords && cinemaLineDelegate.chordSection !== ""
                                x: cinemaLineContent.x
                                y: 0
                                width: cinemaLineDelegate.textWidth
                                horizontalAlignment: cinemaLineDelegate.opposite ? Text.AlignRight : Text.AlignLeft
                                text: cinemaLineDelegate.chordSection.toUpperCase()
                                color: Qt.rgba(0.56, 0.79, 0.90, 0.82)
                                font.family: root.uiFont
                                font.pixelSize: Math.max(10, Math.round(root.chordFontSize * 0.62))
                                font.weight: Font.Bold
                                font.letterSpacing: 1.4
                            }

                            // Lead-in standalone chord progression when no empty line preceded this lyric
                            Row {
                                visible: cinemaLineDelegate.hasLeadChords
                                x: cinemaLineContent.x
                                y: cinemaLineDelegate.sectionTopH
                                spacing: Math.max(8, Math.round(root.chordFontSize * 0.45))

                                Repeater {
                                    model: cinemaLineDelegate.hasLeadChords ? cinemaLineDelegate.chordEntry.leadChords : []
                                    delegate: Rectangle {
                                        required property string modelData
                                        height: Math.round(root.chordFontSize * 1.45)
                                        width: leadChTxt.implicitWidth + Math.round(root.chordFontSize * 0.7)
                                        radius: 6
                                        color: Qt.rgba(1, 0.82, 0.4, 0.14)
                                        border.width: 1
                                        border.color: Qt.rgba(1, 0.82, 0.4, 0.35)
                                        Text {
                                            id: leadChTxt
                                            anchors.centerIn: parent
                                            text: modelData
                                            color: "#ffd166"
                                            font.family: root.uiFont
                                            font.pixelSize: root.chordFontSize
                                            font.weight: Font.Bold
                                        }
                                    }
                                }
                            }

                            // Standalone chord progression (Intro / Interlude / Outro) on an empty lyric line
                            Row {
                                visible: cinemaLineDelegate.hasStandChords
                                x: cinemaLineDelegate.opposite ? parent.width - width : 0
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Math.max(10, Math.round(root.chordFontSize * 0.5))

                                Text {
                                    visible: cinemaLineDelegate.chordSection !== ""
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: cinemaLineDelegate.chordSection.toUpperCase()
                                    color: Qt.rgba(0.56, 0.79, 0.90, 0.85)
                                    font.family: root.uiFont
                                    font.pixelSize: Math.max(11, Math.round(root.chordFontSize * 0.65))
                                    font.weight: Font.Bold
                                    font.letterSpacing: 1.4
                                }

                                Repeater {
                                    model: cinemaLineDelegate.hasStandChords ? cinemaLineDelegate.chordEntry.chords : []
                                    delegate: Rectangle {
                                        required property var modelData
                                        required property int index
                                        readonly property double durNs: Math.max(1, cinemaLineDelegate.line.nextTimeNs - cinemaLineDelegate.line.timeNs)
                                        readonly property int total: cinemaLineDelegate.hasStandChords ? cinemaLineDelegate.chordEntry.chords.length : 1
                                        readonly property double startNs: cinemaLineDelegate.line.timeNs + durNs * (index / total)
                                        readonly property double endNs: cinemaLineDelegate.line.timeNs + durNs * ((index + 1) / total)
                                        readonly property bool active: cinemaLineDelegate.isActive
                                            && root.backend.displayPosNs >= startNs
                                            && root.backend.displayPosNs < endNs

                                        height: Math.round(root.chordFontSize * 1.65)
                                        width: standChTxt.implicitWidth + Math.round(root.chordFontSize * 0.9)
                                        radius: 8
                                        color: active ? Qt.rgba(1, 0.82, 0.4, 0.30) : Qt.rgba(1, 0.82, 0.4, 0.12)
                                        border.width: 1
                                        border.color: active ? "#ffd166" : Qt.rgba(1, 0.82, 0.4, 0.35)
                                        Behavior on color { ColorAnimation { duration: 180 } }

                                        Text {
                                            id: standChTxt
                                            anchors.centerIn: parent
                                            text: modelData.name
                                            color: active ? "#fff3cf" : "#ffd166"
                                            font.family: root.uiFont
                                            font.pixelSize: root.chordFontSize
                                            font.weight: Font.Bold
                                        }
                                    }
                                }
                            }

                            SpicyWordLine {
                                id: cinemaLineContent
                                visible: cinemaLineDelegate.hasWords
                                x: cinemaLineDelegate.opposite ? parent.width - width : 0
                                y: cinemaLineDelegate.topChordPad
                                width: cinemaLineDelegate.textWidth
                                maxWidth: cinemaLineDelegate.textWidth
                                alignRight: cinemaLineDelegate.opposite
                                rowTopPad: cinemaLineDelegate.chordLaneH
                                tokens: cinemaLineDelegate.line.tokens
                                displayPosNs: root.backend.displayPosNs
                                lineActive: cinemaLineDelegate.isActive
                                isPastLine: cinemaLineDelegate.isPast
                                singleLine: false
                                fontFamily: root.uiFont
                                fontSize: root.lyricFontSize
                                fontWeight: Font.ExtraBold
                                // The sung line: words still to come at half white. Other lines are
                                // drawn white and dimmed as a whole by the line opacity.
                                baseColor: cinemaLineDelegate.isActive ? Qt.rgba(1, 1, 1, 0.5) : "#ffffff"
                                litColor: "#ffffff"
                                accentColor: "#ffffff"
                                enableGlow: true
                                prepared: cinemaLineDelegate.dist <= 1
                                glowLevel: cinemaLineDelegate.isActive ? 1.0 : 0.0
                                Behavior on glowLevel { NumberAnimation { duration: 450; easing.type: Easing.OutCubic } }
                                glowStrength: (cinemaLineDelegate.isActive && root.stemsActive)
                                    ? (0.45 + Math.min(0.45, Math.max(0, root.smoothVocal) * 2.2))
                                    : 0.6
                                sungGlow: 0.2
                                glowRadius: Math.round(root.lyricFontSize * 0.22)
                            }

                            // Inline chords floated above the exact word positions on each wrapped row
                            Item {
                                id: inlineChordsLayer
                                visible: cinemaLineDelegate.hasInlineChords
                                x: cinemaLineContent.x
                                y: cinemaLineContent.y
                                width: cinemaLineContent.width
                                height: cinemaLineContent.height
                                z: 2

                                Repeater {
                                    model: cinemaLineDelegate.placedChords
                                    delegate: Item {
                                        id: inlineChordItem
                                        required property var modelData
                                        readonly property bool isCurrent: cinemaLineDelegate.isActive
                                            && root.backend.displayPosNs >= modelData.startNs - 60000000
                                            && root.backend.displayPosNs < modelData.endNs - 60000000
                                        readonly property bool isPassed: cinemaLineDelegate.isPast
                                            || (cinemaLineDelegate.isActive && root.backend.displayPosNs >= modelData.endNs - 60000000)

                                        x: modelData.x
                                        y: modelData.y
                                        width: modelData.w
                                        height: Math.round(root.chordFontSize * 1.28)

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 5
                                            color: inlineChordItem.isCurrent ? Qt.rgba(1, 0.82, 0.4, 0.24) : "transparent"
                                            border.width: inlineChordItem.isCurrent ? 1 : 0
                                            border.color: Qt.rgba(1, 0.82, 0.4, 0.55)
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: inlineChordItem.modelData.name
                                            textFormat: Text.PlainText
                                            color: inlineChordItem.isCurrent ? "#fff3c4"
                                                : (inlineChordItem.isPassed ? Qt.rgba(1, 0.82, 0.4, 0.58) : "#ffd166")
                                            font.family: root.uiFont
                                            font.pixelSize: root.chordFontSize
                                            font.weight: Font.Bold
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                        }
                                    }
                                }
                            }

                            // Background vocals: smaller and softer, lit word by word like the line
                            SpicyWordLine {
                                id: bgLine
                                visible: cinemaLineDelegate.hasBg
                                x: cinemaLineContent.x
                                y: cinemaLineContent.y + cinemaLineContent.contentHeight + Math.round(root.lyricFontSize * 0.08)
                                width: cinemaLineDelegate.textWidth
                                maxWidth: cinemaLineDelegate.textWidth
                                alignRight: cinemaLineDelegate.opposite
                                tokens: cinemaLineDelegate.hasBg ? cinemaLineDelegate.line.bgTokens : []
                                displayPosNs: root.backend.displayPosNs
                                lineActive: cinemaLineDelegate.isActive
                                isPastLine: cinemaLineDelegate.isPast
                                singleLine: false
                                fontFamily: root.uiFont
                                fontSize: Math.round(root.lyricFontSize * 0.62)
                                fontWeight: Font.Bold
                                opacity: 0.8
                                baseColor: cinemaLineDelegate.isActive ? Qt.rgba(1, 1, 1, 0.45) : "#ffffff"
                                litColor: "#ffffff"
                                accentColor: "#ffffff"
                                enableGlow: true
                                prepared: cinemaLineDelegate.hasBg && cinemaLineDelegate.dist <= 1
                                glowLevel: cinemaLineDelegate.isActive ? 0.7 : 0.0
                                Behavior on glowLevel { NumberAnimation { duration: 450; easing.type: Easing.OutCubic } }
                                glowStrength: 0.5
                                sungGlow: 0.15
                                glowRadius: Math.round(root.lyricFontSize * 0.16)
                                motion: 0.8
                            }

                            // Translation / romanization sub-line (from TTML x-translation/x-roman)
                            Text {
                                id: transLine
                                visible: cinemaLineDelegate.hasTrans
                                x: cinemaLineContent.x
                                y: cinemaLineContent.y + cinemaLineContent.contentHeight
                                    + (cinemaLineDelegate.hasBg
                                        ? bgLine.contentHeight + Math.round(root.lyricFontSize * 0.16)
                                        : Math.round(root.lyricFontSize * 0.08))
                                width: cinemaLineDelegate.textWidth
                                horizontalAlignment: cinemaLineDelegate.opposite ? Text.AlignRight : Text.AlignLeft
                                wrapMode: Text.WordWrap
                                text: cinemaLineDelegate.transText
                                color: Qt.rgba(1, 1, 1, 0.55)
                                font.family: root.uiFont
                                font.pixelSize: Math.round(root.lyricFontSize * 0.5)
                                font.weight: Font.Medium
                                font.italic: true
                            }

                            // Trailing standalone chord progression (e.g. Outro after last lyric line)
                            Row {
                                visible: cinemaLineDelegate.hasTailChords
                                x: cinemaLineContent.x
                                y: cinemaLineDelegate.bodyHeight - gapDots.height - cinemaLineDelegate.tailStripH + Math.round(root.chordFontSize * 0.35)
                                spacing: Math.max(8, Math.round(root.chordFontSize * 0.45))

                                Text {
                                    visible: !!(cinemaLineDelegate.chordEntry && cinemaLineDelegate.chordEntry.tailSection)
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: (cinemaLineDelegate.chordEntry && cinemaLineDelegate.chordEntry.tailSection)
                                        ? String(cinemaLineDelegate.chordEntry.tailSection).toUpperCase() : ""
                                    color: Qt.rgba(0.56, 0.79, 0.90, 0.82)
                                    font.family: root.uiFont
                                    font.pixelSize: Math.max(10, Math.round(root.chordFontSize * 0.62))
                                    font.weight: Font.Bold
                                    font.letterSpacing: 1.4
                                }

                                Repeater {
                                    model: cinemaLineDelegate.hasTailChords ? cinemaLineDelegate.chordEntry.tailChords : []
                                    delegate: Rectangle {
                                        required property string modelData
                                        height: Math.round(root.chordFontSize * 1.45)
                                        width: tailChTxt.implicitWidth + Math.round(root.chordFontSize * 0.7)
                                        radius: 6
                                        color: Qt.rgba(1, 0.82, 0.4, 0.14)
                                        border.width: 1
                                        border.color: Qt.rgba(1, 0.82, 0.4, 0.35)
                                        Text {
                                            id: tailChTxt
                                            anchors.centerIn: parent
                                            text: modelData
                                            color: "#ffd166"
                                            font.family: root.uiFont
                                            font.pixelSize: root.chordFontSize
                                            font.weight: Font.Bold
                                        }
                                    }
                                }
                            }

                            // Interlude dots: open up while the music plays on, fill one by one
                            // across the gap, and breathe gently.
                            Item {
                                id: gapDots
                                x: cinemaLineDelegate.opposite ? parent.width - width : 0
                                y: cinemaLineDelegate.hasWords
                                    ? cinemaLineDelegate.bodyHeight - height
                                    : 0
                                readonly property real dot: Math.round(root.lyricFontSize * 0.36)
                                width: dotsRow.implicitWidth * 1.2 + dot // room for the breathing swell
                                height: cinemaLineDelegate.inGap ? dot * 2.6 : 0
                                clip: true
                                Behavior on height { NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }

                                Row {
                                    id: dotsRow
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: cinemaLineDelegate.opposite ? parent.width - width - gapDots.dot * 0.3 : gapDots.dot * 0.3
                                    spacing: gapDots.dot * 0.75
                                    readonly property real breathe: 1 + 0.12 * Math.sin(root.turned * 2 * Math.PI / 1.6)
                                    scale: breathe
                                    transformOrigin: cinemaLineDelegate.opposite ? Item.Right : Item.Left

                                    Repeater {
                                        model: 3
                                        Rectangle {
                                            required property int index
                                            width: gapDots.dot
                                            height: gapDots.dot
                                            radius: width / 2
                                            color: "#ffffff"
                                            opacity: 0.28 + 0.72 * Math.max(0, Math.min(1,
                                                (cinemaLineDelegate.gapProgress - index / 3) * 3))
                                        }
                                    }
                                }
                            }
                        }

                        MouseArea {
                            id: cinemaLineMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: root.pointer
                            onClicked: function(mouse) {
                                root.wakeControls();
                                root.autoFollow = true;
                                // A click on a word jumps to that word; anywhere else on the line,
                                // to the start of the line.
                                const p = mapToItem(cinemaLineContent, mouse.x, mouse.y);
                                const i = cinemaLineDelegate.hasWords ? cinemaLineContent.tokenIndexAt(p.x, p.y) : -1;
                                const pb = mapToItem(bgLine, mouse.x, mouse.y);
                                const j = cinemaLineDelegate.hasBg ? bgLine.tokenIndexAt(pb.x, pb.y) : -1;
                                const tk = i > 0 ? cinemaLineDelegate.line.tokens[i]
                                    : (j >= 0 ? cinemaLineDelegate.line.bgTokens[j] : null);
                                if (tk) {
                                    root.backend.seekToNs(Math.max(0, Number(tk.startNs) - root.backend.offsetNs));
                                } else {
                                    root.backend.seekToLine(cinemaLineDelegate.index);
                                }
                            }
                        }
                    }
                }
            }

            // Lookahead vocal melody ribbon (future pitch preview from the separated vocals stem)
            VocalRibbon {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 84
                width: parent.width * 0.92
                height: 110
                visible: root.stemsActive && (root.backend.pitchPoints || []).length > 1
                    && root.backend.pitchRibbonOn !== false
                points: root.backend.pitchPoints || []
                lineColor: Qt.rgba(1, 1, 1, 1)
            }

            // Instrumental interlude breathing dots
            Row {
                // The lyric lines show their own interlude dots; these are for "music only" tracks
                visible: root.backend.alt === "music" && root.backend.hasTrack && root.backend.lines.length > 0
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 14
                spacing: 8
                Repeater {
                    model: 3
                    Rectangle {
                        required property int index
                        width: 8
                        height: 8
                        radius: 4
                        color: "#ffffff"
                        opacity: 0.625 - 0.375 * Math.cos((root.turned - index * 0.18) * 2 * Math.PI / 1.08)
                    }
                }
            }

            // Empty / Fetching / Offline state
            ColumnLayout {
                anchors.centerIn: parent
                visible: root.backend.lines.length === 0
                spacing: 14
                width: Math.min(460, parent.width * 0.8)

                Kirigami.Icon {
                    Layout.alignment: Qt.AlignHCenter
                    width: 48
                    height: 48
                    source: "lyrics"
                    color: Qt.rgba(1, 1, 1, 0.45)
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    color: Qt.rgba(1, 1, 1, 0.78)
                    font.family: root.uiFont
                    font.pixelSize: 18
                    font.weight: Font.DemiBold
                    text: {
                        if (!root.backend.hasTrack) {
                            return root.backend.spotifyAuthNeeded
                                ? i18n("Spotify Direct enabled — click Authorize Spotify in Widget Settings")
                                : i18n("Play a song to see synced lyrics");
                        }
                        if (root.backend.offline) return i18n("Network lost — retrying automatically when reconnected");
                        if (root.backend.retrying || root.backend.alt === "getting") return i18n("Fetching synced lyrics…");
                        return i18n("No synced lyrics available yet");
                    }
                }

                Rectangle {
                    visible: root.backend.hasTrack && !root.backend.retrying && root.backend.alt !== "getting"
                    Layout.alignment: Qt.AlignHCenter
                    radius: 18
                    implicitWidth: cinemaRetryRow.implicitWidth + 28
                    implicitHeight: cinemaRetryRow.implicitHeight + 16
                    color: Qt.rgba(1, 1, 1, cinemaRetryMouse.containsMouse ? 0.96 : 0.84)
                    Behavior on color { ColorAnimation { duration: 120 } }

                    Row {
                        id: cinemaRetryRow
                        anchors.centerIn: parent
                        spacing: 8

                        Kirigami.Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 15
                            height: 15
                            source: "view-refresh"
                            color: "#091014"
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: i18n("Retry Sync")
                            color: "#091014"
                            font.family: root.uiFont
                            font.pixelSize: 13
                            font.weight: Font.Bold
                        }
                    }

                    MouseArea {
                        id: cinemaRetryMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: root.pointer
                        onClicked: root.backend.retrySync()
                    }
                }
            }

            // Text size: A− / percentage (click = reset) / A+. Also + − 0 on the keyboard.
            Rectangle {
                id: sizeControl
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 14
                radius: height / 2
                implicitHeight: 36
                implicitWidth: sizeRow.implicitWidth + 12
                color: Qt.rgba(1, 1, 1, sizeHover.hovered ? 0.16 : 0.10)
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.12)
                visible: root.backend.lines.length > 0
                opacity: (root.controlsActive || sizeHover.hovered) ? 0.96 : 0.0
                Behavior on opacity { NumberAnimation { duration: 350; easing.type: Easing.OutCubic } }
                Behavior on color { ColorAnimation { duration: 120 } }

                HoverHandler { id: sizeHover }

                component SizeButton: Item {
                    id: sizeBtn
                    property string label
                    property real step
                    property bool enabledStep: true
                    width: 34
                    height: 30
                    opacity: enabledStep ? 1 : 0.35
                    Text {
                        anchors.centerIn: parent
                        text: sizeBtn.label
                        color: sizeBtnMouse.containsMouse && sizeBtn.enabledStep ? "#ffffff" : Qt.rgba(1, 1, 1, 0.80)
                        font.family: root.uiFont
                        font.pixelSize: sizeBtn.step > 0 ? 17 : 13
                        font.weight: Font.Bold
                    }
                    MouseArea {
                        id: sizeBtnMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: root.pointer
                        onClicked: {
                            root.wakeControls();
                            root.fontScaleRequested(root.fontScale + sizeBtn.step);
                        }
                    }
                }

                Row {
                    id: sizeRow
                    anchors.centerIn: parent
                    spacing: 2

                    SizeButton {
                        anchors.verticalCenter: parent.verticalCenter
                        label: "A"
                        step: -0.1
                        enabledStep: root.fontScale > root.minFontScale + 0.001
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 46
                        horizontalAlignment: Text.AlignHCenter
                        text: Math.round(root.fontScale * 100) + "%"
                        color: Qt.rgba(1, 1, 1, resetMouse.containsMouse ? 1.0 : 0.70)
                        font.family: root.uiFont
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        MouseArea {
                            id: resetMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: root.pointer
                            onClicked: {
                                root.wakeControls();
                                root.fontScaleRequested(1.0);
                            }
                        }
                        ToolTip.visible: resetMouse.containsMouse
                        ToolTip.text: i18n("Text size (+ / − keys, click to reset)")
                        ToolTip.delay: 500
                    }

                    SizeButton {
                        anchors.verticalCenter: parent.verticalCenter
                        label: "A"
                        step: 0.1
                        enabledStep: root.fontScale < root.maxFontScale - 0.001
                    }
                }
            }

            // Shown briefly whenever the text size changes
            Rectangle {
                id: sizeToast
                anchors.centerIn: parent
                radius: 14
                implicitWidth: sizeToastText.implicitWidth + 32
                implicitHeight: sizeToastText.implicitHeight + 18
                color: Qt.rgba(0, 0, 0, 0.55)
                opacity: 0
                visible: opacity > 0.01
                Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

                function show() {
                    opacity = 1;
                    sizeToastTimer.restart();
                }

                Timer {
                    id: sizeToastTimer
                    interval: 900
                    onTriggered: sizeToast.opacity = 0
                }

                Text {
                    id: sizeToastText
                    anchors.centerIn: parent
                    text: i18n("Text size %1%", Math.round(root.fontScale * 100))
                    color: "#ffffff"
                    font.family: root.uiFont
                    font.pixelSize: 15
                    font.weight: Font.Bold
                }
            }

            // Resume Sync pill when manually scrolled
            Rectangle {
                visible: !root.autoFollow && root.backend.lines.length > 0
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 18
                radius: 16
                implicitWidth: cinemaResumeLabel.implicitWidth + 26
                implicitHeight: cinemaResumeLabel.implicitHeight + 14
                color: Qt.rgba(1, 1, 1, 0.90)

                Text {
                    id: cinemaResumeLabel
                    anchors.centerIn: parent
                    text: i18n("Resume Sync")
                    color: "#091014"
                    font.family: root.uiFont
                    font.pixelSize: 13
                    font.weight: Font.Bold
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: root.pointer
                    onClicked: {
                        root.wakeControls();
                        root.autoFollow = true;
                        root.scrollToActive();
                    }
                }
            }
        }
    }

}
