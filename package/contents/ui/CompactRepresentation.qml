import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

Item {
    id: root

    required property var backend
    required property var mainRoot
    property color accentColor: "#1ed760"
    property color dominantColor: "#182026"

    readonly property bool isIdle: !backend.hasTrack
    readonly property bool shouldHide: Plasmoid.configuration.hideWhenIdle && isIdle
    readonly property int maxWidthCfg: Plasmoid.configuration.maxPanelWidth
    readonly property int fontSizeCfg: Plasmoid.configuration.panelFontSize
    readonly property bool showArtCfg: Plasmoid.configuration.showAlbumArtInPanel && backend.coverUrl !== ""
    readonly property bool showGlowCfg: Plasmoid.configuration.showAmbientGlow

    readonly property var currentLine: (backend.activeLineIndex >= 0 && backend.activeLineIndex < backend.lines.length)
        ? backend.lines[backend.activeLineIndex]
        : null
    readonly property bool showWordLyrics: backend.alt === "lyric" && currentLine !== null && currentLine.tokens && currentLine.tokens.length > 0

    readonly property real desiredContentWidth: {
        if (shouldHide) {
            return 0;
        }
        const artW = showArtCfg ? (artSize + 8) : 0;
        const innerTextW = showWordLyrics
            ? wordLine.contentWidth
            : fallbackLabel.implicitWidth;
        const paddingW = 24;
        return Math.min(maxWidthCfg, Math.max(showArtCfg ? 140 : 100, artW + innerTextW + paddingW));
    }

    readonly property real artSize: Math.max(18, Math.min(26, height - 8))

    visible: !shouldHide
    Layout.preferredWidth: desiredContentWidth
    Layout.minimumWidth: shouldHide ? 0 : Math.min(desiredContentWidth, 140)
    Layout.maximumWidth: shouldHide ? 0 : maxWidthCfg
    Layout.fillHeight: true

    Behavior on Layout.preferredWidth {
        NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
    }

    // Ambient glass pill
    Rectangle {
        id: pillBg
        anchors.fill: parent
        anchors.topMargin: 2
        anchors.bottomMargin: 2
        radius: Math.min(height / 2, 11)
        color: {
            if (showGlowCfg && backend.hasTrack) {
                return Qt.rgba(
                    root.dominantColor.r * 0.55 + 0.05,
                    root.dominantColor.g * 0.55 + 0.05,
                    root.dominantColor.b * 0.55 + 0.06,
                    pillHover.containsMouse ? 0.52 : 0.38
                );
            }
            return pillHover.containsMouse
                ? Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.12)
                : Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.06);
        }
        border.width: 1
        border.color: (showGlowCfg && backend.hasTrack)
            ? Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, backend.isPlaying ? 0.45 : 0.20)
            : Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.14)

        Behavior on color { ColorAnimation { duration: 300 } }
        Behavior on border.color { ColorAnimation { duration: 300 } }

        // Subtle left-to-right song progress accent along bottom edge of pill
        Rectangle {
            visible: backend.hasTrack && backend.percentage > 0
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.leftMargin: pillBg.radius * 0.6
            anchors.bottomMargin: 1
            height: 2
            radius: 1
            width: Math.max(0, (parent.width - pillBg.radius * 1.2) * Math.min(1, backend.percentage / 100))
            color: root.accentColor
            opacity: backend.isPlaying ? 0.85 : 0.35
            Behavior on width { NumberAnimation { duration: 250 } }
        }
    }

    MouseArea {
        id: pillHover
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        cursorShape: Qt.PointingHandCursor
        onClicked: function(mouse) {
            if (mouse.button === Qt.MiddleButton) {
                backend.playPause();
                return;
            }
            if (Plasmoid.configuration.clickOpensPopup) {
                mainRoot.expanded = !mainRoot.expanded;
            } else {
                backend.playPause();
            }
        }
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: 10
        spacing: 8

        // Rounded album art button (direct play/pause toggle)
        Item {
            id: artContainer
            visible: root.showArtCfg
            Layout.preferredWidth: root.artSize
            Layout.preferredHeight: root.artSize
            Layout.alignment: Qt.AlignVCenter

            Image {
                id: coverImage
                anchors.fill: parent
                source: backend.coverUrl
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                visible: false
            }

            Rectangle {
                id: coverMask
                anchors.fill: parent
                radius: 5
                visible: false
                layer.enabled: true
            }

            MultiEffect {
                anchors.fill: parent
                source: coverImage
                maskEnabled: true
                maskSource: coverMask
                opacity: backend.isPlaying ? 1.0 : 0.65
            }

            Rectangle {
                anchors.fill: parent
                radius: 5
                color: Qt.rgba(0, 0, 0, artMouse.containsMouse ? 0.55 : (backend.isPlaying ? 0.0 : 0.35))
                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: parent.width * 0.65
                    height: width
                    source: backend.isPlaying ? "media-playback-pause" : "media-playback-start"
                    color: "#ffffff"
                    visible: artMouse.containsMouse || !backend.isPlaying
                }
            }

            MouseArea {
                id: artMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: backend.playPause()
            }
        }

        // Lyric / Track Viewport
        Item {
            id: lyricViewport
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            // Word-by-word kinetic karaoke lyric line
            Item {
                id: wordTrackWrapper
                visible: root.showWordLyrics
                anchors.verticalCenter: parent.verticalCenter
                height: wordLine.contentHeight
                width: wordLine.contentWidth

                property real targetPanX: {
                    if (wordLine.contentWidth <= lyricViewport.width) {
                        return 0;
                    }
                    const focusCenter = wordLine.activeWordX + wordLine.activeWordWidth * 0.5;
                    const desired = (lyricViewport.width * 0.45) - focusCenter;
                    const minX = lyricViewport.width - wordLine.contentWidth;
                    return Math.max(minX, Math.min(0, desired));
                }

                x: targetPanX
                Behavior on x {
                    NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
                }

                opacity: backend.isPlaying ? 1.0 : 0.68
                Behavior on opacity { NumberAnimation { duration: 200 } }

                SpicyWordLine {
                    id: wordLine
                    tokens: root.currentLine ? root.currentLine.tokens : []
                    displayPosNs: backend.displayPosNs
                    lineActive: true
                    isPastLine: false
                    singleLine: true
                    fontSize: root.fontSizeCfg
                    fontWeight: Font.DemiBold
                    baseColor: showGlowCfg
                        ? Qt.rgba(1, 1, 1, 0.42)
                        : Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.42)
                    litColor: showGlowCfg ? "#ffffff" : Kirigami.Theme.textColor
                    accentColor: root.accentColor
                    enableGlow: root.showGlowCfg
                }
            }

            // Fallback label for intro/interlude/no-lyrics/idle states
            Row {
                id: fallbackRow
                visible: !root.showWordLyrics
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6

                // Animated breathing dots during musical interlude
                Row {
                    visible: backend.alt === "music" && backend.isPlaying
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 3
                    Repeater {
                        model: 3
                        Rectangle {
                            required property int index
                            width: 4
                            height: 4
                            radius: 2
                            color: root.accentColor
                            SequentialAnimation on opacity {
                                running: backend.alt === "music" && backend.isPlaying
                                loops: Animation.Infinite
                                PauseAnimation { duration: index * 180 }
                                NumberAnimation { from: 0.25; to: 1.0; duration: 480; easing.type: Easing.InOutSine }
                                NumberAnimation { from: 1.0; to: 0.25; duration: 480; easing.type: Easing.InOutSine }
                            }
                        }
                    }
                }

                Text {
                    id: fallbackLabel
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, Math.max(40, lyricViewport.width - (backend.alt === "music" ? 26 : 0)))
                    elide: Text.ElideRight
                    font.pixelSize: root.fontSizeCfg
                    font.weight: Font.Medium
                    renderType: Text.NativeRendering
                    color: showGlowCfg && backend.hasTrack
                        ? Qt.rgba(1, 1, 1, backend.isPlaying ? 0.90 : 0.65)
                        : Kirigami.Theme.textColor
                    text: {
                        if (!backend.hasTrack) {
                            return "♪ Lyrics";
                        }
                        const trackLabel = backend.title !== ""
                            ? (backend.artist !== "" ? backend.title + " • " + backend.artist : backend.title)
                            : backend.fallbackText;
                        if (backend.alt === "getting") {
                            return trackLabel + "  (syncing…)";
                        }
                        return "♪ " + trackLabel;
                    }
                }
            }
        }
    }
}
