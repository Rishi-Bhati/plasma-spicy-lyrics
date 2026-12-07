import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

Item {
    id: root

    required property var backend
    required property var mainRoot
    property color accentColor: "#22e58b"
    property color dominantColor: "#141920"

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

    // Soft left/right alpha gradient mask so overflowing lines fade cleanly instead of slicing letters
    Item {
        id: edgeFadeMask
        anchors.fill: lyricViewport
        visible: false
        layer.enabled: true

        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.06; color: "white" }
                GradientStop { position: 0.94; color: "white" }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }
    }

    Item {
        id: lyricViewport
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: 8
        clip: true
        visible: false
        layer.enabled: true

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
                height: wordLine.contentHeight + 8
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
                    baseColor: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.36)
                    litColor: Kirigami.Theme.textColor
                    accentColor: root.accentColor
                    enableGlow: true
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
                    font.family: "Noto Sans"
                    font.pixelSize: root.fontSizeCfg
                    font.weight: Font.DemiBold
                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, backend.hasTrack ? 0.88 : 0.55)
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

    MultiEffect {
        anchors.fill: lyricViewport
        source: lyricViewport
        maskEnabled: true
        maskSource: edgeFadeMask
    }
}
