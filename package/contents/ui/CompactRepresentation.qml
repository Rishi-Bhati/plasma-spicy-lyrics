import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

Item {
    id: root

    required property var backend
    required property var mainRoot
    property color accentColor: "#ffffff"
    property color dominantColor: "#14161b"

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

    // Directly visible viewport (no offscreen MultiEffect mask hiding panel text)
    Item {
        id: lyricViewport
        anchors.fill: parent
        anchors.leftMargin: 10
        anchors.rightMargin: 10
        clip: true

        Item {
            id: lineSlideContainer
            anchors.fill: parent

            ParallelAnimation {
                id: lineEnterAnim
                NumberAnimation {
                    target: lineSlideContainer
                    property: "opacity"
                    from: 0.30
                    to: 1.0
                    duration: 190
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: lineSlideContainer
                    property: "y"
                    from: 5
                    to: 0
                    duration: 190
                    easing.type: Easing.OutCubic
                }
            }

            Item {
                id: wordTrackWrapper
                visible: root.showWordLyrics
                anchors.verticalCenter: parent.verticalCenter
                height: wordLine.contentHeight + 10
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
                    anchors.verticalCenter: parent.verticalCenter
                    tokens: root.currentLine ? root.currentLine.tokens : []
                    displayPosNs: backend.displayPosNs
                    lineActive: true
                    isPastLine: false
                    singleLine: true
                    fontFamily: "Noto Sans"
                    fontSize: root.fontSizeCfg
                    fontWeight: Font.Bold
                    baseColor: Qt.rgba(1, 1, 1, 0.36)
                    litColor: "#ffffff"
                    accentColor: "#ffffff"
                    enableGlow: true
                }

                // Soft white glow around the active taskbar lyrics
                MultiEffect {
                    anchors.fill: wordLine
                    source: wordLine
                    opacity: backend.isPlaying ? 0.65 : 0.20
                    shadowEnabled: true
                    shadowColor: "#ffffff"
                    shadowBlur: 0.85
                    shadowHorizontalOffset: 0
                    shadowVerticalOffset: 0
                }
            }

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
                            color: "#ffffff"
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
                    font.family: "Noto Sans"
                    font.pixelSize: root.fontSizeCfg
                    font.weight: Font.DemiBold
                    color: Qt.rgba(1, 1, 1, backend.hasTrack ? 0.90 : 0.55)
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
