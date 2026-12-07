import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

Item {
    id: root

    required property var backend
    required property var mainRoot
    property color accentColor: "#1ed760"
    property color dominantColor: "#182026"

    readonly property bool isIdle: !backend.hasTrack
    readonly property bool shouldHide: Plasmoid.configuration.hideWhenIdle && isIdle
    readonly property int fixedWidth: shouldHide ? 0 : Plasmoid.configuration.panelWidth
    readonly property int fontSizeCfg: Plasmoid.configuration.panelFontSize

    readonly property var currentLine: (backend.activeLineIndex >= 0 && backend.activeLineIndex < backend.lines.length)
        ? backend.lines[backend.activeLineIndex]
        : null
    readonly property bool showWordLyrics: backend.alt === "lyric" && currentLine !== null && currentLine.tokens && currentLine.tokens.length > 0

    // Constant fixed size so the taskbar never shifts as lyric lines change
    visible: !shouldHide
    Layout.preferredWidth: fixedWidth
    Layout.minimumWidth: fixedWidth
    Layout.maximumWidth: fixedWidth
    Layout.fillHeight: true

    Connections {
        target: root.backend
        function onActiveLineIndexChanged() {
            lineEnterAnim.restart();
        }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        cursorShape: Qt.PointingHandCursor
        onClicked: function(mouse) {
            if (mouse.button === Qt.MiddleButton) {
                backend.playPause();
                return;
            }
            mainRoot.expanded = !mainRoot.expanded;
        }
    }

    // Pure lyrics directly on the panel (no pill, no border, no thumbnail)
    Item {
        id: lyricViewport
        anchors.fill: parent
        anchors.leftMargin: 6
        anchors.rightMargin: 6
        clip: true

        Item {
            id: lineSlideContainer
            anchors.fill: parent

            ParallelAnimation {
                id: lineEnterAnim
                NumberAnimation {
                    target: lineSlideContainer
                    property: "opacity"
                    from: 0.35
                    to: 1.0
                    duration: 180
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: lineSlideContainer
                    property: "y"
                    from: 4
                    to: 0
                    duration: 180
                    easing.type: Easing.OutCubic
                }
            }

            // Word-by-word synced lyric line
            Item {
                id: wordTrackWrapper
                visible: root.showWordLyrics
                anchors.verticalCenter: parent.verticalCenter
                height: wordLine.contentHeight
                width: wordLine.contentWidth

                property real targetPanX: {
                    if (wordLine.contentWidth <= lyricViewport.width) {
                        return (lyricViewport.width - wordLine.contentWidth) * 0.5;
                    }
                    const focusCenter = wordLine.activeWordX + wordLine.activeWordWidth * 0.5;
                    const desired = (lyricViewport.width * 0.45) - focusCenter;
                    const minX = lyricViewport.width - wordLine.contentWidth;
                    return Math.max(minX, Math.min(0, desired));
                }

                x: targetPanX
                Behavior on x {
                    NumberAnimation { duration: 280; easing.type: Easing.OutCubic }
                }

                opacity: backend.isPlaying ? 1.0 : 0.60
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
                    baseColor: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.36)
                    litColor: Kirigami.Theme.textColor
                    accentColor: root.accentColor
                    enableGlow: false
                }
            }

            // Minimal fallback text for intro/interlude/no-lyrics/idle
            Row {
                visible: !root.showWordLyrics
                anchors.centerIn: parent
                spacing: 6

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
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, Math.max(40, lyricViewport.width - (backend.alt === "music" ? 26 : 0)))
                    elide: Text.ElideRight
                    font.pixelSize: root.fontSizeCfg
                    font.weight: Font.Medium
                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, backend.hasTrack ? 0.85 : 0.55)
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
