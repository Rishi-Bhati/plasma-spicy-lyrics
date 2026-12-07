import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

Item {
    id: root

    required property var backend
    property color accentColor: "#1ed760"
    property color dominantColor: "#12161c"

    property bool autoFollow: true

    Layout.preferredWidth: 440
    Layout.preferredHeight: 580
    Layout.minimumWidth: 340
    Layout.minimumHeight: 420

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

    function scrollToActive() {
        if (!autoFollow || backend.lines.length === 0) {
            return;
        }
        const target = Math.max(0, backend.activeLineIndex);
        lyricsList.currentIndex = target;
    }

    Connections {
        target: backend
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

    // Dynamic Spicy Lyrics glass canvas
    Rectangle {
        id: backdrop
        anchors.fill: parent
        radius: 14
        clip: true
        color: "#0b0d12"

        // Blurred album art background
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
            saturation: 0.45
            brightness: -0.25
            opacity: 0.85
        }

        // Ambient radial accent glow + contrast scrim
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.rgba(root.dominantColor.r * 0.45, root.dominantColor.g * 0.45, root.dominantColor.b * 0.45, 0.68) }
                GradientStop { position: 0.55; color: Qt.rgba(0.05, 0.06, 0.09, 0.80) }
                GradientStop { position: 1.0; color: Qt.rgba(0.03, 0.04, 0.06, 0.94) }
            }
        }

        // Subtle animated top ambient bloom
        Rectangle {
            width: parent.width * 0.9
            height: 220
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.topMargin: -110
            radius: 110
            color: root.accentColor
            opacity: backend.isPlaying ? 0.14 : 0.06
            Behavior on opacity { NumberAnimation { duration: 400 } }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 18
            spacing: 14

            // Header: Album Art + Track Info + Sync Badge
            RowLayout {
                Layout.fillWidth: true
                spacing: 14

                Item {
                    Layout.preferredWidth: 56
                    Layout.preferredHeight: 56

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
                        radius: 10
                        visible: false
                        layer.enabled: true
                    }

                    MultiEffect {
                        anchors.fill: parent
                        source: headerArt
                        visible: backend.coverUrl !== ""
                        maskEnabled: true
                        maskSource: headerArtMask
                        shadowEnabled: true
                        shadowColor: Qt.rgba(0, 0, 0, 0.55)
                        shadowBlur: 0.6
                        shadowVerticalOffset: 4
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 10
                        visible: backend.coverUrl === ""
                        color: Qt.rgba(1, 1, 1, 0.08)
                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 28
                            height: 28
                            source: "folder-music-symbolic"
                            color: Qt.rgba(1, 1, 1, 0.65)
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 3

                    Text {
                        Layout.fillWidth: true
                        text: backend.title !== "" ? backend.title : i18n("No active music")
                        color: "#ffffff"
                        font.pixelSize: 16
                        font.weight: Font.Bold
                        elide: Text.ElideRight
                        renderType: Text.NativeRendering
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: backend.artistsDisplay !== ""
                        text: backend.artistsDisplay + (backend.album !== "" ? "  •  " + backend.album : "")
                        color: Qt.rgba(1, 1, 1, 0.68)
                        font.pixelSize: 12
                        elide: Text.ElideRight
                        renderType: Text.NativeRendering
                    }

                    RowLayout {
                        spacing: 6
                        Layout.topMargin: 2

                        Rectangle {
                            radius: 6
                            color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.22)
                            border.width: 1
                            border.color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.45)
                            implicitWidth: badgeText.implicitWidth + 14
                            implicitHeight: badgeText.implicitHeight + 6

                            Text {
                                id: badgeText
                                anchors.centerIn: parent
                                font.pixelSize: 10
                                font.weight: Font.Bold
                                font.letterSpacing: 0.7
                                color: Qt.lighter(root.accentColor, 1.35)
                                text: {
                                    if (!backend.hasTrack) return "IDLE";
                                    if (backend.alt === "getting") return "FETCHING";
                                    if (backend.alt === "no_lyric") return "NO LYRICS";
                                    return backend.hasWordSync ? "WORD SYNC" : "LINE SYNC";
                                }
                            }
                        }

                        // Interlude breathing indicator
                        Row {
                            visible: root.inInterlude && backend.isPlaying
                            spacing: 4
                            Layout.leftMargin: 4
                            Repeater {
                                model: 3
                                Rectangle {
                                    required property int index
                                    width: 5
                                    height: 5
                                    radius: 2.5
                                    color: root.accentColor
                                    SequentialAnimation on opacity {
                                        running: root.inInterlude && backend.isPlaying
                                        loops: Animation.Infinite
                                        PauseAnimation { duration: index * 180 }
                                        NumberAnimation { from: 0.25; to: 1.0; duration: 480 }
                                        NumberAnimation { from: 1.0; to: 0.25; duration: 480 }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Subtle divider
            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Qt.rgba(1, 1, 1, 0.08)
            }

            // Synced Lyrics Canvas
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ListView {
                    id: lyricsList
                    anchors.fill: parent
                    clip: true
                    spacing: 14
                    model: backend.lines
                    boundsBehavior: Flickable.StopAtBounds
                    highlightRangeMode: root.autoFollow ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange
                    preferredHighlightBegin: height * 0.30
                    preferredHighlightEnd: height * 0.42
                    highlightMoveDuration: 420
                    highlightMoveVelocity: -1

                    topMargin: 28
                    bottomMargin: height * 0.45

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
                        id: lineDelegate
                        required property var modelData
                        required property int index

                        readonly property bool isActive: index === backend.activeLineIndex
                        readonly property bool isPast: backend.activeLineIndex >= 0 && index < backend.activeLineIndex
                        readonly property int dist: Math.abs(index - Math.max(0, backend.activeLineIndex))
                        readonly property real targetOpacity: isActive
                            ? 1.0
                            : (isPast ? 0.34 : (dist === 1 ? 0.58 : (dist === 2 ? 0.40 : 0.26)))
                        readonly property real targetScale: isActive ? 1.0 : 0.95

                        width: lyricsList.width
                        height: lineContent.contentHeight + 12

                        opacity: targetOpacity
                        scale: targetScale
                        transformOrigin: Item.Left

                        Behavior on opacity { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
                        Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }

                        Rectangle {
                            anchors.fill: parent
                            anchors.leftMargin: -6
                            anchors.rightMargin: -6
                            radius: 8
                            color: Qt.rgba(1, 1, 1, lineMouse.containsMouse ? 0.07 : 0.0)
                            Behavior on color { ColorAnimation { duration: 140 } }
                        }

                        SpicyWordLine {
                            id: lineContent
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 8
                            maxWidth: parent.width - 8
                            tokens: lineDelegate.modelData.tokens
                            displayPosNs: backend.displayPosNs
                            lineActive: lineDelegate.isActive
                            isPastLine: lineDelegate.isPast
                            singleLine: false
                            fontSize: lineDelegate.isActive ? 20 : 18
                            fontWeight: Font.Bold
                            baseColor: Qt.rgba(1, 1, 1, 0.34)
                            litColor: "#ffffff"
                            accentColor: root.accentColor
                            enableGlow: lineDelegate.isActive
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

                // Empty / Loading / No-Lyrics Placeholder
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: backend.lines.length === 0
                    spacing: 10
                    width: parent.width * 0.8

                    Kirigami.Icon {
                        Layout.alignment: Qt.AlignHCenter
                        width: 44
                        height: 44
                        source: "lyrics"
                        color: Qt.rgba(1, 1, 1, 0.45)
                    }

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        color: Qt.rgba(1, 1, 1, 0.72)
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        text: {
                            if (!backend.hasTrack) return i18n("Play a song to see synced lyrics");
                            if (backend.alt === "getting") return i18n("Fetching synced lyrics…");
                            return i18n("No synced lyrics available for this track");
                        }
                    }
                }

                // Floating "Resume Sync" pill when user scrolls manually
                Rectangle {
                    visible: !root.autoFollow && backend.lines.length > 0
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 10
                    radius: 14
                    implicitWidth: resumeLabel.implicitWidth + 24
                    implicitHeight: resumeLabel.implicitHeight + 12
                    color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.90)

                    Text {
                        id: resumeLabel
                        anchors.centerIn: parent
                        text: i18n("Resume Sync")
                        color: "#091014"
                        font.pixelSize: 12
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

            // Footer: Interactive Progress Bar & Transport Controls
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 8

                // Clickable seek bar
                Item {
                    id: seekBar
                    Layout.fillWidth: true
                    height: 18

                    readonly property real ratio: backend.lengthNs > 0
                        ? Math.max(0, Math.min(1, backend.displayPosNs / backend.lengthNs))
                        : 0

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: seekMouse.containsMouse ? 6 : 4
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
                        width: 12
                        height: 12
                        radius: 6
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

                // Timestamps + Transport buttons
                Item {
                    Layout.fillWidth: true
                    height: 36

                    Text {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.rgba(1, 1, 1, 0.58)
                        font.pixelSize: 11
                        font.family: "monospace"
                        text: backend.formatTimeNs(backend.displayPosNs)
                    }

                    Row {
                        anchors.centerIn: parent
                        spacing: 18

                        Item {
                            width: 32
                            height: 32
                            anchors.verticalCenter: parent.verticalCenter
                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 20
                                height: 20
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
                            width: 36
                            height: 36
                            radius: 18
                            color: playMouse.containsMouse ? Qt.lighter(root.accentColor, 1.15) : root.accentColor
                            Behavior on color { ColorAnimation { duration: 120 } }

                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 20
                                height: 20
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
                            width: 32
                            height: 32
                            anchors.verticalCenter: parent.verticalCenter
                            Kirigami.Icon {
                                anchors.centerIn: parent
                                width: 20
                                height: 20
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
                        font.pixelSize: 11
                        font.family: "monospace"
                        text: backend.formatTimeNs(backend.lengthNs)
                    }
                }
            }
        }
    }
}
