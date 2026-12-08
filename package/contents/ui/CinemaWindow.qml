import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import QtQuick.Window
import org.kde.kirigami as Kirigami

Window {
    id: win

    required property var backend
    required property var mainRoot

    property bool autoFollow: true
    property bool controlsActive: true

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

    function wakeControls() {
        controlsActive = true;
        idleTimer.restart();
    }

    function scrollToActive() {
        if (!autoFollow || backend.lines.length === 0) {
            return;
        }
        cinemaLyricsList.currentIndex = Math.max(0, backend.activeLineIndex);
    }

    onClosing: function(close) {
        close.accepted = false;
        closeCinema();
    }

    Component.onCompleted: {
        wakeControls();
        Qt.callLater(scrollToActive);
    }

    Connections {
        target: win.backend
        function onActiveLineIndexChanged() {
            win.scrollToActive();
        }
        function onLinesChanged() {
            win.autoFollow = true;
            Qt.callLater(win.scrollToActive);
        }
    }

    Timer {
        id: idleTimer
        interval: 3200
        repeat: false
        onTriggered: win.controlsActive = false
    }

    Timer {
        id: resumeSyncTimer
        interval: 5500
        repeat: false
        onTriggered: {
            win.autoFollow = true;
            win.scrollToActive();
        }
    }

    Item {
        id: keyRoot
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: win.closeCinema()
        Keys.onPressed: function(event) {
            win.wakeControls();
            if (event.key === Qt.Key_Space) {
                win.backend.playPause();
                event.accepted = true;
            } else if (event.key === Qt.Key_Left) {
                win.backend.seekToSeconds(Math.max(0, (win.backend.displayPosNs / 1000000000) - 5));
                event.accepted = true;
            } else if (event.key === Qt.Key_Right) {
                const maxSec = win.backend.lengthNs > 0 ? (win.backend.lengthNs / 1000000000) : 1e9;
                win.backend.seekToSeconds(Math.min(maxSec, (win.backend.displayPosNs / 1000000000) + 5));
                event.accepted = true;
            } else if (event.key === Qt.Key_N) {
                win.backend.nextTrack();
                event.accepted = true;
            } else if (event.key === Qt.Key_P) {
                win.backend.previousTrack();
                event.accepted = true;
            } else if (event.key === Qt.Key_F11 || event.key === Qt.Key_Q) {
                win.closeCinema();
                event.accepted = true;
            }
        }

        // Track mouse movement across the whole cinema view to reveal controls
        HoverHandler {
            onPointChanged: win.wakeControls()
        }

        // Animated blurred album-art mesh backdrop (Spicetify Spicy Lyrics / Beautiful Lyrics style)
        Item {
            id: ambientBackdrop
            anchors.fill: parent
            clip: true

            Image {
                id: artSource
                anchors.fill: parent
                source: win.backend.coverUrl
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                visible: false
            }

            Item {
                id: orbA
                width: Math.max(parent.width, parent.height) * 1.15
                height: width
                anchors.centerIn: parent
                anchors.horizontalCenterOffset: -parent.width * 0.16
                anchors.verticalCenterOffset: -parent.height * 0.10

                NumberAnimation on rotation {
                    from: 0
                    to: 360
                    duration: 46000
                    loops: Animation.Infinite
                    running: win.visible && win.backend.isPlaying && win.backend.coverUrl !== ""
                }

                MultiEffect {
                    anchors.fill: parent
                    source: artSource
                    visible: win.backend.coverUrl !== ""
                    blurEnabled: true
                    blur: 1.0
                    blurMax: 64
                    saturation: 1.15
                    brightness: -0.28
                    opacity: 0.44
                }
            }

            Item {
                id: orbB
                width: Math.max(parent.width, parent.height) * 1.05
                height: width
                anchors.centerIn: parent
                anchors.horizontalCenterOffset: parent.width * 0.18
                anchors.verticalCenterOffset: parent.height * 0.14

                NumberAnimation on rotation {
                    from: 360
                    to: 0
                    duration: 58000
                    loops: Animation.Infinite
                    running: win.visible && win.backend.isPlaying && win.backend.coverUrl !== ""
                }

                MultiEffect {
                    anchors.fill: parent
                    source: artSource
                    visible: win.backend.coverUrl !== ""
                    blurEnabled: true
                    blur: 1.0
                    blurMax: 64
                    saturation: 1.05
                    brightness: -0.34
                    opacity: 0.30
                }
            }

            // Deep cinema vignette keeping white lyrics ultra-legible
            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.rgba(0.02, 0.03, 0.05, 0.56) }
                    GradientStop { position: 0.5; color: Qt.rgba(0.02, 0.03, 0.05, 0.44) }
                    GradientStop { position: 1.0; color: Qt.rgba(0.02, 0.03, 0.05, 0.72) }
                }
            }
        }

        // Main Split Cinema Stage
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Math.max(36, Math.round(parent.width * 0.06))
            anchors.rightMargin: Math.max(36, Math.round(parent.width * 0.05))
            anchors.topMargin: Math.max(28, Math.round(parent.height * 0.05))
            anchors.bottomMargin: Math.max(28, Math.round(parent.height * 0.05))
            spacing: Math.max(36, Math.round(parent.width * 0.05))

            // Left Column: Album Art + Track Meta + Minimal Transport Controls
            Item {
                Layout.preferredWidth: Math.min(400, Math.max(260, Math.round(win.width * 0.31)))
                Layout.fillHeight: true

                ColumnLayout {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    spacing: 18

                    // Album Art with soft glow
                    Item {
                        id: coverBox
                        readonly property real artSize: Math.min(parent.width, Math.max(220, Math.round(win.height * 0.36)))
                        Layout.preferredWidth: artSize
                        Layout.preferredHeight: artSize
                        Layout.alignment: Qt.AlignHCenter

                        Image {
                            id: coverImg
                            anchors.fill: parent
                            source: win.backend.coverUrl
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            visible: false
                        }

                        Rectangle {
                            id: coverMask
                            anchors.fill: parent
                            radius: 18
                            visible: false
                            layer.enabled: true
                        }

                        // Soft ambient shadow behind cover
                        MultiEffect {
                            anchors.fill: coverRendered
                            source: coverRendered
                            visible: win.backend.coverUrl !== ""
                            shadowEnabled: true
                            shadowColor: Qt.rgba(0, 0, 0, 0.65)
                            shadowBlur: 1.0
                            shadowVerticalOffset: 10
                            shadowHorizontalOffset: 0
                        }

                        MultiEffect {
                            id: coverRendered
                            anchors.fill: parent
                            source: coverImg
                            visible: win.backend.coverUrl !== ""
                            maskEnabled: true
                            maskSource: coverMask
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: 18
                            visible: win.backend.coverUrl === ""
                            color: Qt.rgba(1, 1, 1, 0.07)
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

                    // Track title + artist + status pill
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Text {
                            Layout.fillWidth: true
                            text: win.backend.title !== "" ? win.backend.title : i18n("No active music")
                            color: "#ffffff"
                            font.family: "Noto Sans"
                            font.pixelSize: Math.max(20, Math.min(28, Math.round(win.height * 0.028)))
                            font.weight: Font.Bold
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: win.backend.artistsDisplay !== ""
                            text: win.backend.artistsDisplay
                            color: Qt.rgba(1, 1, 1, 0.72)
                            font.family: "Noto Sans"
                            font.pixelSize: Math.max(14, Math.min(18, Math.round(win.height * 0.018)))
                            font.weight: Font.Medium
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }

                        RowLayout {
                            spacing: 6
                            visible: win.backend.hasTrack || win.backend.spotifyAuthNeeded

                            Rectangle {
                                width: 6
                                height: 6
                                radius: 3
                                visible: win.backend.hasTrack
                                color: (win.backend.offline && win.backend.lines.length === 0) ? "#f87171" : "#ffffff"
                            }

                            Text {
                                font.family: "Noto Sans"
                                font.pixelSize: 10
                                font.weight: Font.Bold
                                font.letterSpacing: 0.7
                                color: (win.backend.offline && win.backend.lines.length === 0) ? "#fca5a5" : Qt.rgba(1, 1, 1, 0.68)
                                text: {
                                    if (!win.backend.hasTrack) {
                                        return win.backend.spotifyAuthNeeded ? "AUTH" : "";
                                    }
                                    if (win.backend.retrying || win.backend.alt === "getting") return "SYNCING";
                                    if (win.backend.lines.length === 0) {
                                        if (win.backend.offline) return "OFFLINE";
                                        if (win.backend.alt === "no_lyric") return "NO LYRICS";
                                    }
                                    let mode = win.backend.hasWordSync ? "WORD" : "LINE";
                                    if (win.backend.fromStore) mode = "SAVED • " + mode;
                                    if (win.backend.offline) mode = "OFFLINE • " + mode;
                                    return win.backend.activeSource === "spotify" ? ("SPOTIFY • " + mode) : mode;
                                }
                            }
                        }
                    }

                    // Seek Bar & Transport Controls (calmly dim when idle, bright on hover/activity)
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        opacity: (win.controlsActive || seekMouse.containsMouse || controlsHover.hovered) ? 0.96 : 0.34
                        Behavior on opacity { NumberAnimation { duration: 350; easing.type: Easing.OutCubic } }

                        HoverHandler {
                            id: controlsHover
                        }

                        Item {
                            id: cinemaSeekBar
                            Layout.fillWidth: true
                            height: 16

                            readonly property real ratio: win.backend.lengthNs > 0
                                ? Math.max(0, Math.min(1, win.backend.displayPosNs / win.backend.lengthNs))
                                : 0

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                height: seekMouse.containsMouse ? 6 : 4
                                radius: height / 2
                                color: Qt.rgba(1, 1, 1, 0.18)
                                Behavior on height { NumberAnimation { duration: 120 } }

                                Rectangle {
                                    width: parent.width * cinemaSeekBar.ratio
                                    height: parent.height
                                    radius: parent.radius
                                    color: "#ffffff"
                                }
                            }

                            Rectangle {
                                visible: seekMouse.containsMouse && win.backend.lengthNs > 0
                                width: 12
                                height: 12
                                radius: 6
                                color: "#ffffff"
                                anchors.verticalCenter: parent.verticalCenter
                                x: Math.max(0, Math.min(parent.width - width, parent.width * cinemaSeekBar.ratio - width / 2))
                            }

                            MouseArea {
                                id: seekMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                enabled: win.backend.lengthNs > 0
                                cursorShape: Qt.PointingHandCursor
                                onClicked: function(mouse) {
                                    win.wakeControls();
                                    const frac = Math.max(0, Math.min(1, mouse.x / width));
                                    win.backend.seekToSeconds((win.backend.lengthNs / 1000000000) * frac);
                                }
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                            height: 40

                            Text {
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                color: Qt.rgba(1, 1, 1, 0.62)
                                font.family: "Noto Sans"
                                font.pixelSize: 11
                                text: win.backend.formatTimeNs(win.backend.displayPosNs)
                            }

                            Row {
                                anchors.centerIn: parent
                                spacing: 20

                                Item {
                                    width: 34
                                    height: 34
                                    anchors.verticalCenter: parent.verticalCenter
                                    Kirigami.Icon {
                                        anchors.centerIn: parent
                                        width: 22
                                        height: 22
                                        source: "media-skip-backward"
                                        color: prevMouse.containsMouse ? "#ffffff" : Qt.rgba(1, 1, 1, 0.80)
                                    }
                                    MouseArea {
                                        id: prevMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            win.wakeControls();
                                            win.backend.previousTrack();
                                        }
                                    }
                                }

                                Rectangle {
                                    width: 42
                                    height: 42
                                    radius: 21
                                    color: Qt.rgba(1, 1, 1, playMouse.containsMouse ? 1.0 : 0.90)
                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Kirigami.Icon {
                                        anchors.centerIn: parent
                                        width: 22
                                        height: 22
                                        source: win.backend.isPlaying ? "media-playback-pause" : "media-playback-start"
                                        color: "#091014"
                                    }

                                    MouseArea {
                                        id: playMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            win.wakeControls();
                                            win.backend.playPause();
                                        }
                                    }
                                }

                                Item {
                                    width: 34
                                    height: 34
                                    anchors.verticalCenter: parent.verticalCenter
                                    Kirigami.Icon {
                                        anchors.centerIn: parent
                                        width: 22
                                        height: 22
                                        source: "media-skip-forward"
                                        color: nextMouse.containsMouse ? "#ffffff" : Qt.rgba(1, 1, 1, 0.80)
                                    }
                                    MouseArea {
                                        id: nextMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            win.wakeControls();
                                            win.backend.nextTrack();
                                        }
                                    }
                                }
                            }

                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                color: Qt.rgba(1, 1, 1, 0.62)
                                font.family: "Noto Sans"
                                font.pixelSize: 11
                                text: win.backend.formatTimeNs(win.backend.lengthNs)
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
                    visible: false
                    layer.enabled: true

                    ListView {
                        id: cinemaLyricsList
                        anchors.fill: parent
                        clip: true
                        spacing: Math.max(20, Math.round(win.height * 0.025))
                        model: win.backend.lines
                        boundsBehavior: Flickable.StopAtBounds
                        highlightRangeMode: win.autoFollow ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange
                        preferredHighlightBegin: height * 0.34
                        preferredHighlightEnd: height * 0.46
                        highlightMoveDuration: 340
                        highlightMoveVelocity: -1

                        topMargin: Math.round(height * 0.30)
                        bottomMargin: Math.round(height * 0.45)

                        onMovementStarted: {
                            win.autoFollow = false;
                            resumeSyncTimer.restart();
                        }

                        WheelHandler {
                            onWheel: {
                                win.autoFollow = false;
                                resumeSyncTimer.restart();
                            }
                        }

                        delegate: Item {
                            id: cinemaLineDelegate
                            required property var modelData
                            required property int index

                            readonly property bool isActive: index === win.backend.activeLineIndex
                            readonly property bool isPast: win.backend.activeLineIndex >= 0 && index < win.backend.activeLineIndex
                            readonly property int dist: Math.abs(index - Math.max(0, win.backend.activeLineIndex))
                            readonly property real targetOpacity: isActive
                                ? 1.0
                                : (isPast ? 0.32 : (dist === 1 ? 0.60 : (dist === 2 ? 0.38 : 0.22)))
                            readonly property real targetScale: isActive ? 1.0 : 0.91

                            width: cinemaLyricsList.width
                            height: cinemaLineContent.contentHeight + 16

                            opacity: targetOpacity
                            scale: targetScale
                            transformOrigin: Item.Left

                            Behavior on opacity { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
                            Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }

                            Rectangle {
                                anchors.fill: parent
                                anchors.leftMargin: -12
                                anchors.rightMargin: -12
                                radius: 12
                                color: Qt.rgba(1, 1, 1, cinemaLineMouse.containsMouse ? 0.06 : 0.0)
                                Behavior on color { ColorAnimation { duration: 120 } }
                            }

                            SpicyWordLine {
                                id: cinemaLineContent
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 12
                                maxWidth: parent.width - 12
                                tokens: cinemaLineDelegate.modelData.tokens
                                displayPosNs: win.backend.displayPosNs
                                lineActive: cinemaLineDelegate.isActive
                                isPastLine: cinemaLineDelegate.isPast
                                singleLine: false
                                fontFamily: "Noto Sans"
                                fontSize: Math.max(24, Math.min(40, Math.round(Math.min(win.width, win.height) * 0.036)))
                                fontWeight: Font.Bold
                                baseColor: Qt.rgba(1, 1, 1, 0.34)
                                litColor: "#ffffff"
                                accentColor: "#ffffff"
                                enableGlow: true
                                splitLetters: cinemaLineDelegate.dist <= 2
                                glowLevel: cinemaLineDelegate.isActive ? 1.0 : 0.0
                                Behavior on glowLevel { NumberAnimation { duration: 450; easing.type: Easing.OutCubic } }
                                glowStrength: 0.95
                                sungGlow: 0.42
                                glowRadius: 16
                            }

                            MouseArea {
                                id: cinemaLineMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    win.wakeControls();
                                    win.autoFollow = true;
                                    win.backend.seekToLine(cinemaLineDelegate.index);
                                }
                            }
                        }
                    }
                }

                MultiEffect {
                    anchors.fill: cinemaLyricsViewport
                    source: cinemaLyricsViewport
                    maskEnabled: true
                    maskSource: cinemaFadeMask
                }

                // Instrumental interlude breathing dots
                Row {
                    visible: win.inInterlude && win.backend.hasTrack && win.backend.lines.length > 0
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
                            SequentialAnimation on opacity {
                                running: win.visible && win.inInterlude && win.backend.isPlaying
                                loops: Animation.Infinite
                                PauseAnimation { duration: index * 180 }
                                NumberAnimation { from: 0.25; to: 1.0; duration: 540; easing.type: Easing.InOutSine }
                                NumberAnimation { from: 1.0; to: 0.25; duration: 540; easing.type: Easing.InOutSine }
                            }
                        }
                    }
                }

                // Empty / Fetching / Offline state
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: win.backend.lines.length === 0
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
                        font.family: "Noto Sans"
                        font.pixelSize: 18
                        font.weight: Font.DemiBold
                        text: {
                            if (!win.backend.hasTrack) {
                                return win.backend.spotifyAuthNeeded
                                    ? i18n("Spotify Direct enabled — click Authorize Spotify in Widget Settings")
                                    : i18n("Play a song to see synced lyrics");
                            }
                            if (win.backend.offline) return i18n("Network lost — retrying automatically when reconnected");
                            if (win.backend.retrying || win.backend.alt === "getting") return i18n("Fetching synced lyrics…");
                            return i18n("No synced lyrics available yet");
                        }
                    }

                    Rectangle {
                        visible: win.backend.hasTrack && !win.backend.retrying && win.backend.alt !== "getting"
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
                                font.family: "Noto Sans"
                                font.pixelSize: 13
                                font.weight: Font.Bold
                            }
                        }

                        MouseArea {
                            id: cinemaRetryMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.backend.retrySync()
                        }
                    }
                }

                // Resume Sync pill when manually scrolled
                Rectangle {
                    visible: !win.autoFollow && win.backend.lines.length > 0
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
                        font.family: "Noto Sans"
                        font.pixelSize: 13
                        font.weight: Font.Bold
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            win.wakeControls();
                            win.autoFollow = true;
                            win.scrollToActive();
                        }
                    }
                }
            }
        }

        // Top-Right Floating Controls (Retry + Exit Cinema) — auto-fade on mouse idle
        Row {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: 20
            anchors.rightMargin: 24
            spacing: 10
            opacity: (win.controlsActive || topControlsHover.hovered) ? 0.94 : 0.0
            visible: opacity > 0.01
            Behavior on opacity { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }

            HoverHandler {
                id: topControlsHover
            }

            Rectangle {
                width: 34
                height: 34
                radius: 17
                color: Qt.rgba(1, 1, 1, topRetryMouse.containsMouse ? 0.22 : 0.10)
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.14)
                Behavior on color { ColorAnimation { duration: 120 } }

                Kirigami.Icon {
                    id: topRetryIcon
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: "view-refresh"
                    color: "#ffffff"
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
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        win.wakeControls();
                        win.backend.retrySync();
                    }
                }

                ToolTip.visible: topRetryMouse.containsMouse
                ToolTip.text: i18n("Retry lyric sync")
                ToolTip.delay: 300
            }

            Rectangle {
                width: exitRow.implicitWidth + 20
                height: 34
                radius: 17
                color: Qt.rgba(1, 1, 1, exitMouse.containsMouse ? 0.24 : 0.12)
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.16)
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
                        color: "#ffffff"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: i18n("Exit (Esc)")
                        color: "#ffffff"
                        font.family: "Noto Sans"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }
                }

                MouseArea {
                    id: exitMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: win.closeCinema()
                }
            }
        }
    }
}
