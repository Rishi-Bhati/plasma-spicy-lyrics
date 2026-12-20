import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

Item {
    id: root

    required property var backend
    property var mainRoot: null
    property color accentColor: "#22e58b"
    property color dominantColor: "#141920"

    property bool autoFollow: true
    property bool syncOpen: false

    Layout.preferredWidth: 340
    Layout.preferredHeight: 410
    Layout.minimumWidth: 280
    Layout.minimumHeight: 320

    // A closed popup stays loaded. Nothing in here follows the clock while it is.
    readonly property bool live: Window.window !== null && Window.window.visible
    readonly property double audioPosNs: live ? backend.audioPosNs : 0

    function scrollToActive() {
        if (!autoFollow || backend.lines.length === 0) {
            return;
        }
        lyricsList.currentIndex = Math.max(0, backend.activeLineIndex);
    }

    Connections {
        target: root.backend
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
        interval: 5500
        repeat: false
        onTriggered: {
            root.autoFollow = true;
            root.scrollToActive();
        }
    }

    // Seamless ambient canvas inside Plasma's native popup frame (no double border, no sharp circle)
    Item {
        id: backdrop
        anchors.fill: parent
        clip: true

        Image {
            id: bgCover
            anchors.fill: parent
            source: backend.coverUrl
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            visible: false
        }

        MultiEffect {
            anchors.fill: parent
            source: bgCover
            visible: backend.coverUrl !== ""
            blurEnabled: true
            blur: 1.0
            blurMax: 64
            saturation: 0.70
            brightness: -0.35
            opacity: 0.42
        }

        // Smooth top-to-bottom ambient glow wash (no hard circle edges)
        Rectangle {
            anchors.fill: parent
            radius: 8
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, backend.isPlaying ? 0.05 : 0.02) }
                GradientStop { position: 0.50; color: Qt.rgba(0, 0, 0, 0.06) }
                GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.22) }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 8

            // Minimal Header
            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                Item {
                    Layout.preferredWidth: 38
                    Layout.preferredHeight: 38

                    Image {
                        id: headerArt
                        anchors.fill: parent
                        source: backend.coverUrl
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        visible: false
                    }

                    Rectangle {
                        id: headerArtMask
                        anchors.fill: parent
                        radius: 7
                        visible: false
                        layer.enabled: true
                    }

                    MultiEffect {
                        anchors.fill: parent
                        source: headerArt
                        visible: backend.coverUrl !== ""
                        maskEnabled: true
                        maskSource: headerArtMask
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 7
                        visible: backend.coverUrl === ""
                        color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.08)
                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 20
                            height: 20
                            source: "folder-music-symbolic"
                            color: Kirigami.Theme.textColor
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Text {
                        Layout.fillWidth: true
                        text: backend.title !== "" ? backend.title : i18n("No active music")
                        textFormat: Text.PlainText
                        color: "#ffffff"
                        font.family: "Noto Sans"
                        font.pixelSize: 14
                        font.weight: Font.Bold
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: backend.artistsDisplay !== ""
                        text: backend.artistsDisplay
                        textFormat: Text.PlainText
                        color: Qt.rgba(1, 1, 1, 0.68)
                        font.family: "Noto Sans"
                        font.pixelSize: 11
                        elide: Text.ElideRight
                    }
                }

                // Subtle sync status + Retry button
                RowLayout {
                    spacing: 6

                    Rectangle {
                        width: 6
                        height: 6
                        radius: 3
                        visible: backend.hasTrack
                        color: (backend.offline && backend.lines.length === 0) ? "#f87171" : "#ffffff"
                    }

                    Text {
                        font.family: "Noto Sans"
                        font.pixelSize: 9
                        font.weight: Font.Bold
                        font.letterSpacing: 0.6
                        color: (backend.offline && backend.lines.length === 0) ? "#fca5a5" : Qt.rgba(1, 1, 1, 0.85)
                        text: {
                            if (!backend.hasTrack) {
                                return backend.spotifyAuthNeeded ? "AUTH" : "";
                            }
                            if (backend.retrying || backend.alt === "getting") return "SYNCING";
                            if (backend.lines.length === 0) {
                                if (backend.offline) return "OFFLINE";
                                if (backend.alt === "no_lyric") return "NO LYRICS";
                            }
                            let mode = backend.hasWordSync ? "WORD" : "LINE";
                            if (backend.fromStore) mode = "SAVED • " + mode;
                            if (backend.offline) mode = "OFFLINE • " + mode;
                            return backend.activeSource === "spotify" ? ("SPOTIFY • " + mode) : mode;
                        }
                    }

                    Rectangle {
                        id: timingBtn
                        Layout.preferredWidth: 24
                        Layout.preferredHeight: 24
                        width: 24
                        height: 24
                        radius: 12
                        color: Qt.rgba(1, 1, 1, (timingMouse.containsMouse || root.syncOpen) ? 0.16 : 0.06)
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: "chronometer"
                            color: "#ffffff"
                        }

                        // Marks songs that have their own timing fix
                        Rectangle {
                            visible: backend.trackOffsetMs !== 0
                            anchors.right: parent.right
                            anchors.top: parent.top
                            width: 6
                            height: 6
                            radius: 3
                            color: "#5ee6a0"
                        }

                        MouseArea {
                            id: timingMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.syncOpen = !root.syncOpen
                        }

                        ToolTip.visible: timingMouse.containsMouse
                        ToolTip.text: i18n("Lyric timing (%1)", backend.formatOffset(backend.offsetMs))
                        ToolTip.delay: 400
                    }

                    Rectangle {
                        id: retryIconBtn
                        Layout.preferredWidth: 24
                        Layout.preferredHeight: 24
                        width: 24
                        height: 24
                        radius: 12
                        color: Qt.rgba(1, 1, 1, retryIconMouse.containsMouse ? 0.16 : 0.06)
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Kirigami.Icon {
                            id: retryIcon
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: "view-refresh"
                            color: "#ffffff"
                            RotationAnimator on rotation {
                                from: 0
                                to: 360
                                duration: 900
                                loops: Animation.Infinite
                                running: backend.retrying || backend.alt === "getting"
                                onRunningChanged: {
                                    if (!running) {
                                        retryIcon.rotation = 0;
                                    }
                                }
                            }
                        }

                        MouseArea {
                            id: retryIconMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.retrySync()
                        }

                        ToolTip.visible: retryIconMouse.containsMouse
                        ToolTip.text: backend.lines.length === 0 ? i18n("Retry lyric sync")
                            : (backend.providerName === "" || backend.provider === "file") ? i18n("Wrong lyrics? Try another source")
                            : i18n("Lyrics from %1. Wrong? Try another source", backend.providerName)
                        ToolTip.delay: 400
                    }

                    Rectangle {
                        id: karaokeBtn
                        Layout.preferredWidth: 24
                        Layout.preferredHeight: 24
                        width: 24
                        height: 24
                        radius: 12
                        color: backend.karaokeWanted ? Qt.rgba(1, 1, 1, karaokeMouse.containsMouse ? 0.34 : 0.26)
                            : Qt.rgba(1, 1, 1, karaokeMouse.containsMouse ? 0.16 : 0.06)
                        border.width: backend.karaokeState === "error" ? 1 : 0
                        border.color: Qt.rgba(1, 0.45, 0.4, 0.8)
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: "audio-input-microphone-symbolic"
                            color: "#ffffff"
                            SequentialAnimation on opacity {
                                running: backend.karaokeState === "loading" || backend.karaokeState === "waiting"
                                loops: Animation.Infinite
                                onRunningChanged: if (!running) parent.opacity = 1
                                NumberAnimation { to: 0.3; duration: 600; easing.type: Easing.InOutSine }
                                NumberAnimation { to: 1.0; duration: 600; easing.type: Easing.InOutSine }
                            }
                        }

                        MouseArea {
                            id: karaokeMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.karaokeWanted = !backend.karaokeWanted
                        }

                        ToolTip.visible: karaokeMouse.containsMouse
                        ToolTip.text: backend.karaokeTip
                        ToolTip.delay: 400
                    }

                    Rectangle {
                        id: cinemaBtn
                        Layout.preferredWidth: 24
                        Layout.preferredHeight: 24
                        visible: root.mainRoot !== null
                        width: 24
                        height: 24
                        radius: 12
                        color: Qt.rgba(1, 1, 1, cinemaMouse.containsMouse ? 0.16 : 0.06)
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: "view-fullscreen"
                            color: "#ffffff"
                        }

                        MouseArea {
                            id: cinemaMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (root.mainRoot) {
                                    root.mainRoot.expanded = false;
                                    root.mainRoot.cinemaOpen = true;
                                }
                            }
                        }

                        ToolTip.visible: cinemaMouse.containsMouse
                        ToolTip.text: i18n("Cinema Mode")
                        ToolTip.delay: 400
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Qt.rgba(1, 1, 1, 0.08)
            }

            // Vertical fade mask so top/bottom lyric lines melt smoothly
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                Item {
                    id: listFadeMask
                    anchors.fill: lyricsViewport
                    visible: false
                    layer.enabled: true
                    Rectangle {
                        anchors.fill: parent
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: "transparent" }
                            GradientStop { position: 0.08; color: "white" }
                            GradientStop { position: 0.88; color: "white" }
                            GradientStop { position: 1.0; color: "transparent" }
                        }
                    }
                }

                Item {
                    id: lyricsViewport
                    anchors.fill: parent
                    visible: backend.lines.length > 0
                    // Hiding this and showing a copy would also take the mouse away from the list
                    layer.enabled: true
                    layer.effect: MultiEffect {
                        maskEnabled: true
                        maskSource: listFadeMask
                    }

                    ListView {
                        id: lyricsList
                        anchors.fill: parent
                        clip: true
                        spacing: 12
                        model: backend.lines
                        boundsBehavior: Flickable.StopAtBounds
                        highlightRangeMode: root.autoFollow ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange
                        preferredHighlightBegin: height * 0.28
                        preferredHighlightEnd: height * 0.42
                        highlightMoveDuration: 300
                        highlightMoveVelocity: -1

                        topMargin: 22
                        bottomMargin: height * 0.45

                        onMovementStarted: {
                            root.autoFollow = false;
                            resumeSyncTimer.restart();
                        }

                        LyricWheelScroller {
                            id: popupWheelScroller
                            flickable: lyricsList
                            notchStep: 110
                            touchpadGain: 2.5
                            onScrolled: {
                                root.autoFollow = false;
                                resumeSyncTimer.restart();
                            }
                        }

                        WheelHandler {
                            acceptedDevices: PointerDevice.AllDevices
                            onWheel: function(event) { popupWheelScroller.wheel(event); }
                        }

                        delegate: Item {
                            id: lineDelegate
                            required property var modelData
                            required property int index

                            readonly property bool isActive: index === backend.activeLineIndex
                            readonly property bool isPast: backend.activeLineIndex >= 0 && index < backend.activeLineIndex
                            readonly property int dist: Math.abs(index - Math.max(0, backend.activeLineIndex))
                            readonly property real targetOpacity: isActive
                                ? 1.0
                                : (isPast ? 0.34 : (dist === 1 ? 0.60 : (dist === 2 ? 0.40 : 0.26)))
                            readonly property real targetScale: isActive ? 1.0 : 0.9

                            width: lyricsList.width
                            height: lineContent.contentHeight + 10

                            opacity: targetOpacity
                            scale: targetScale
                            transformOrigin: Item.Left

                            Behavior on opacity { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
                            Behavior on scale { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }

                            Rectangle {
                                anchors.fill: parent
                                anchors.leftMargin: -4
                                anchors.rightMargin: -4
                                radius: 6
                                color: Qt.rgba(1, 1, 1, lineMouse.containsMouse ? 0.07 : 0.0)
                                Behavior on color { ColorAnimation { duration: 120 } }
                            }

                            SpicyWordLine {
                                id: lineContent
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 4
                                maxWidth: parent.width - 4
                                tokens: lineDelegate.modelData.tokens
                                displayPosNs: root.live ? backend.displayPosNs : 0
                                lineActive: lineDelegate.isActive
                                isPastLine: lineDelegate.isPast
                                singleLine: false
                                fontFamily: "Noto Sans"
                                fontSize: 17
                                fontWeight: Font.Bold
                                baseColor: Qt.rgba(1, 1, 1, 0.34)
                                litColor: "#ffffff"
                                accentColor: root.accentColor
                                enableGlow: true
                                prepared: root.live && lineDelegate.dist <= 1
                                glowLevel: lineDelegate.isActive ? 1.0 : 0.0
                                Behavior on glowLevel { NumberAnimation { duration: 450; easing.type: Easing.OutCubic } }
                                glowStrength: 1.0
                                sungGlow: 0.4
                                glowRadius: 12
                            }

                            MouseArea {
                                id: lineMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.autoFollow = true;
                                    backend.seekToLine(lineDelegate.index);
                                }
                            }
                        }
                    }
                }

                ColumnLayout {
                    anchors.centerIn: parent
                    visible: backend.lines.length === 0
                    spacing: 8
                    width: parent.width * 0.8

                    Kirigami.Icon {
                        Layout.alignment: Qt.AlignHCenter
                        width: 34
                        height: 34
                        source: "lyrics"
                        color: Qt.rgba(1, 1, 1, 0.45)
                    }

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        color: Qt.rgba(1, 1, 1, 0.72)
                        font.family: "Noto Sans"
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        text: {
                            if (!backend.hasTrack) {
                                return backend.spotifyAuthNeeded
                                    ? i18n("Spotify Direct enabled — click Authorize Spotify in Widget Settings")
                                    : (backend.helperBroken
                                        ? i18n("The widget's helper program does not start. Run install.sh again to rebuild it.")
                                        : i18n("Play a song to see synced lyrics"));
                            }
                            if (backend.offline) return i18n("Offline and no saved lyrics for this song — retrying automatically when reconnected");
                            if (backend.retrying || backend.alt === "getting") return i18n("Fetching synced lyrics…");
                            return i18n("No synced lyrics available yet");
                        }
                    }

                    Rectangle {
                        visible: backend.hasTrack && !backend.retrying && backend.alt !== "getting"
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: 4
                        radius: 14
                        implicitWidth: retryPillRow.implicitWidth + 22
                        implicitHeight: retryPillRow.implicitHeight + 12
                        color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, retryPillMouse.containsMouse ? 0.95 : 0.82)
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Row {
                            id: retryPillRow
                            anchors.centerIn: parent
                            spacing: 6

                            Kirigami.Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 13
                                height: 13
                                source: "view-refresh"
                                color: "#091014"
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: i18n("Retry Sync")
                                color: "#091014"
                                font.family: "Noto Sans"
                                font.pixelSize: 11
                                font.weight: Font.Bold
                            }
                        }

                        MouseArea {
                            id: retryPillMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: backend.retrySync()
                        }
                    }
                }

                Rectangle {
                    visible: !root.autoFollow && backend.lines.length > 0
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 8
                    radius: 12
                    implicitWidth: resumeLabel.implicitWidth + 20
                    implicitHeight: resumeLabel.implicitHeight + 10
                    color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.90)

                    Text {
                        id: resumeLabel
                        anchors.centerIn: parent
                        text: i18n("Resume Sync")
                        color: "#091014"
                        font.family: "Noto Sans"
                        font.pixelSize: 11
                        font.weight: Font.Bold
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.autoFollow = true;
                            root.scrollToActive();
                        }
                    }
                }
            }

            // Compact Seek Bar & Transport Controls
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4

                Item {
                    id: seekBar
                    Layout.fillWidth: true
                    height: 14

                    readonly property real ratio: backend.lengthNs > 0
                        ? Math.max(0, Math.min(1, root.audioPosNs / backend.lengthNs))
                        : 0

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: seekMouse.containsMouse ? 5 : 3
                        radius: height / 2
                        color: Qt.rgba(1, 1, 1, 0.16)
                        Behavior on height { NumberAnimation { duration: 120 } }

                        Rectangle {
                            width: parent.width * seekBar.ratio
                            height: parent.height
                            radius: parent.radius
                            color: root.accentColor
                        }
                    }

                    Rectangle {
                        visible: seekMouse.containsMouse && backend.lengthNs > 0
                        width: 10
                        height: 10
                        radius: 5
                        color: "#ffffff"
                        anchors.verticalCenter: parent.verticalCenter
                        x: Math.max(0, Math.min(parent.width - width, parent.width * seekBar.ratio - width / 2))
                    }

                    MouseArea {
                        id: seekMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: backend.lengthNs > 0
                        cursorShape: Qt.PointingHandCursor
                        onClicked: function(mouse) {
                            const frac = Math.max(0, Math.min(1, mouse.x / width));
                            backend.seekToSeconds((backend.lengthNs / 1000000000) * frac);
                        }
                    }
                }

                Item {
                    Layout.fillWidth: true
                    height: 30

                    Text {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.rgba(1, 1, 1, 0.58)
                        font.family: "Noto Sans"
                        font.pixelSize: 10
                        text: backend.formatTimeNs(root.audioPosNs)
                    }

                    Row {
                        anchors.centerIn: parent
                        spacing: 14

                        Item {
                            width: 26
                            height: 26
                            anchors.verticalCenter: parent.verticalCenter
                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 17
                                height: 17
                                source: "media-skip-backward"
                                color: prevMouse.containsMouse ? "#ffffff" : Qt.rgba(1, 1, 1, 0.78)
                            }
                            MouseArea {
                                id: prevMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.previousTrack()
                            }
                        }

                        Rectangle {
                            width: 30
                            height: 30
                            radius: 15
                            color: Qt.rgba(1, 1, 1, playMouse.containsMouse ? 1.0 : 0.90)
                            Behavior on color { ColorAnimation { duration: 120 } }

                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 17
                                height: 17
                                source: backend.isPlaying ? "media-playback-pause" : "media-playback-start"
                                color: "#091014"
                            }

                            MouseArea {
                                id: playMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.playPause()
                            }
                        }

                        Item {
                            width: 26
                            height: 26
                            anchors.verticalCenter: parent.verticalCenter
                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 17
                                height: 17
                                source: "media-skip-forward"
                                color: nextMouse.containsMouse ? "#ffffff" : Qt.rgba(1, 1, 1, 0.78)
                            }
                            MouseArea {
                                id: nextMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.nextTrack()
                            }
                        }
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.rgba(1, 1, 1, 0.58)
                        font.family: "Noto Sans"
                        font.pixelSize: 10
                        text: backend.formatTimeNs(backend.lengthNs)
                    }
                }
            }
        }
    }

    // Lyric timing tool over the lyrics (toggled by the stopwatch button in the header)
    SyncPanel {
        backend: root.backend
        compact: true
        z: 50
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 10
        anchors.bottomMargin: 70
        visible: root.syncOpen
        onCloseRequested: root.syncOpen = false
    }
}
