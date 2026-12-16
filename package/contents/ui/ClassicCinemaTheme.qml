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
    property bool inInterlude: false
    property bool autoFollow: true

    signal closeRequested()
    signal wakeRequested()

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

    function scrollToActive() {
        if (!autoFollow || backend.lines.length === 0) {
            return;
        }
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
        interval: 5500
        repeat: false
        onTriggered: {
            root.autoFollow = true;
            root.scrollToActive();
        }
    }

    // Animated blurred album-art mesh backdrop (Spicetify Spicy Lyrics / Beautiful Lyrics style)
    Item {
        id: ambientBackdrop
        anchors.fill: parent
        clip: true

        // The cover, blurred once at thumbnail size. What turns on screen is a plain picture.
        Image {
            id: artSource
            width: 256
            height: 256
            source: root.backend.coverUrl
            sourceSize: Qt.size(256, 256)
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            visible: false
        }

        component Orb: Item {
            id: orb
            property real span: 1.15 // relative to the longer side of the screen
            property alias saturation: blurred.saturation
            property alias brightness: blurred.brightness
            property real secondsPerTurn: 46 // negative = the other way round
            width: Math.max(root.width, root.height) * span * thumb.width / artSource.width
            height: width
            anchors.centerIn: parent
            visible: root.backend.coverUrl !== ""
            rotation: root.turned / secondsPerTurn * 360

            Item {
                id: thumb
                // Room for the blur to fade out, so that the turning picture has no edges
                width: artSource.width + 2 * blurred.blurMax
                height: width
                visible: false
                layer.enabled: true
                layer.smooth: true
                MultiEffect {
                    id: blurred
                    anchors.centerIn: parent
                    width: artSource.width
                    height: artSource.height
                    source: artSource
                    blurEnabled: true
                    blur: 1.0
                    blurMax: 32
                }
            }
            ShaderEffectSource {
                anchors.fill: parent
                sourceItem: thumb
                smooth: true
            }
        }

        Orb {
            anchors.horizontalCenterOffset: -parent.width * 0.16
            anchors.verticalCenterOffset: -parent.height * 0.10
            saturation: 1.15
            brightness: -0.28
            opacity: 0.44
        }

        Orb {
            span: 1.05
            anchors.horizontalCenterOffset: parent.width * 0.18
            anchors.verticalCenterOffset: parent.height * 0.14
            secondsPerTurn: -58
            saturation: 1.05
            brightness: -0.34
            opacity: 0.30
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
            Layout.preferredWidth: Math.min(400, Math.max(260, Math.round(root.width * 0.31)))
            Layout.fillHeight: true

            ColumnLayout {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 18

                // Album Art with soft glow
                Item {
                    id: coverBox
                    readonly property real artSize: Math.min(parent.width, Math.max(220, Math.round(root.height * 0.36)))
                    Layout.preferredWidth: artSize
                    Layout.preferredHeight: artSize
                    Layout.alignment: Qt.AlignHCenter

                    Image {
                        id: coverImg
                        anchors.fill: parent
                        source: root.backend.coverUrl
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
                        visible: root.backend.coverUrl !== ""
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
                        visible: root.backend.coverUrl !== ""
                        maskEnabled: true
                        maskSource: coverMask
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 18
                        visible: root.backend.coverUrl === ""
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
                        text: root.backend.title !== "" ? root.backend.title : i18n("No active music")
                        textFormat: Text.PlainText
                        color: "#ffffff"
                        font.family: "Noto Sans"
                        font.pixelSize: Math.max(20, Math.min(28, Math.round(root.height * 0.028)))
                        font.weight: Font.Bold
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.backend.artistsDisplay !== ""
                        text: root.backend.artistsDisplay
                        textFormat: Text.PlainText
                        color: Qt.rgba(1, 1, 1, 0.72)
                        font.family: "Noto Sans"
                        font.pixelSize: Math.max(14, Math.min(18, Math.round(root.height * 0.018)))
                        font.weight: Font.Medium
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }

                    RowLayout {
                        spacing: 6
                        visible: root.backend.hasTrack || root.backend.spotifyAuthNeeded

                        Rectangle {
                            width: 6
                            height: 6
                            radius: 3
                            visible: root.backend.hasTrack
                            color: (root.backend.offline && root.backend.lines.length === 0) ? "#f87171" : "#ffffff"
                        }

                        Text {
                            font.family: "Noto Sans"
                            font.pixelSize: 10
                            font.weight: Font.Bold
                            font.letterSpacing: 0.7
                            color: (root.backend.offline && root.backend.lines.length === 0) ? "#fca5a5" : Qt.rgba(1, 1, 1, 0.68)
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

                // Seek Bar & Transport Controls (calmly dim when idle, bright on hover/activity)
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    opacity: (root.controlsActive || seekMouse.containsMouse || controlsHover.hovered) ? 0.96 : 0.34
                    Behavior on opacity { NumberAnimation { duration: 350; easing.type: Easing.OutCubic } }

                    HoverHandler {
                        id: controlsHover
                    }

                    Item {
                        id: cinemaSeekBar
                        Layout.fillWidth: true
                        height: 16

                        readonly property real ratio: root.backend.lengthNs > 0
                            ? Math.max(0, Math.min(1, root.backend.audioPosNs / root.backend.lengthNs))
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
                            visible: seekMouse.containsMouse && root.backend.lengthNs > 0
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
                            enabled: root.backend.lengthNs > 0
                            cursorShape: Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                root.wakeControls();
                                const frac = Math.max(0, Math.min(1, mouse.x / width));
                                root.backend.seekToSeconds((root.backend.lengthNs / 1000000000) * frac);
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
                            text: root.backend.formatTimeNs(root.backend.audioPosNs)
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
                                        root.wakeControls();
                                        root.backend.previousTrack();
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
                                    source: root.backend.isPlaying ? "media-playback-pause" : "media-playback-start"
                                    color: "#091014"
                                }

                                MouseArea {
                                    id: playMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.wakeControls();
                                        root.backend.playPause();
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
                                        root.wakeControls();
                                        root.backend.nextTrack();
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
                            text: root.backend.formatTimeNs(root.backend.lengthNs)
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
                    spacing: Math.max(20, Math.round(root.height * 0.025))
                    model: root.backend.lines
                    boundsBehavior: Flickable.StopAtBounds
                    highlightRangeMode: root.autoFollow ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange
                    preferredHighlightBegin: height * 0.34
                    preferredHighlightEnd: height * 0.46
                    highlightMoveDuration: 340
                    highlightMoveVelocity: -1

                    topMargin: Math.round(height * 0.30)
                    bottomMargin: Math.round(height * 0.45)

                    onMovementStarted: {
                        root.autoFollow = false;
                        resumeSyncTimer.restart();
                    }

                    WheelHandler {
                        onWheel: {
                            root.autoFollow = false;
                            resumeSyncTimer.restart();
                        }
                    }

                    delegate: Item {
                        id: cinemaLineDelegate
                        required property var modelData
                        required property int index

                        readonly property bool isActive: index === root.backend.activeLineIndex
                        readonly property bool isPast: root.backend.activeLineIndex >= 0 && index < root.backend.activeLineIndex
                        readonly property int dist: Math.abs(index - Math.max(0, root.backend.activeLineIndex))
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
                            displayPosNs: root.backend.displayPosNs
                            lineActive: cinemaLineDelegate.isActive
                            isPastLine: cinemaLineDelegate.isPast
                            singleLine: false
                            fontFamily: "Noto Sans"
                            fontSize: Math.max(24, Math.min(40, Math.round(Math.min(root.width, root.height) * 0.036)))
                            fontWeight: Font.Bold
                            baseColor: Qt.rgba(1, 1, 1, 0.34)
                            litColor: "#ffffff"
                            accentColor: "#ffffff"
                            enableGlow: true
                            prepared: cinemaLineDelegate.dist <= 1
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
                                root.wakeControls();
                                root.autoFollow = true;
                                root.backend.seekToLine(cinemaLineDelegate.index);
                            }
                        }
                    }
                }
            }

            // Instrumental interlude breathing dots
            Row {
                visible: root.inInterlude && root.backend.hasTrack && root.backend.lines.length > 0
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
                    font.family: "Noto Sans"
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
                        onClicked: root.backend.retrySync()
                    }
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
                    font.family: "Noto Sans"
                    font.pixelSize: 13
                    font.weight: Font.Bold
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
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
