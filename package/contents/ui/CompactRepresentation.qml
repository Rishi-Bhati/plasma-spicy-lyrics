import QtQuick
import QtQuick.Layouts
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

    // Line shown in the panel. Hands off to the next line a little early (once the current
    // line's last word has started) so the incoming line is fully in when its first word starts.
    readonly property int shownLineIndex: {
        const lines = backend.lines;
        const idx = backend.activeLineIndex;
        if (!lines || idx + 1 >= lines.length) {
            return idx;
        }
        const next = lines[idx + 1];
        const cur = idx >= 0 ? lines[idx] : null;
        const curTokens = cur ? cur.tokens : [];
        const lastStarted = !cur || !curTokens || curTokens.length === 0
            || backend.displayPosNs >= curTokens[curTokens.length - 1].startNs;
        return (lastStarted && backend.displayPosNs >= next.timeNs - 220000000) ? idx + 1 : idx;
    }
    readonly property var currentLine: (shownLineIndex >= 0 && shownLineIndex < backend.lines.length)
        ? backend.lines[shownLineIndex]
        : null
    readonly property bool showWordLyrics: backend.alt === "lyric" && currentLine !== null && currentLine.tokens && currentLine.tokens.length > 0

    // Constant fixed size so the taskbar never shifts as lyric lines change
    visible: !shouldHide
    Layout.preferredWidth: fixedWidth
    Layout.minimumWidth: fixedWidth
    Layout.maximumWidth: fixedWidth
    Layout.fillHeight: true

    onShownLineIndexChanged: showLine(shownLineIndex)
    Component.onCompleted: Qt.callLater(() => root.showLine(root.shownLineIndex))

    // Two slots: the front one shows the current line, the back one is pre-built with the
    // next line so a line change is a pure crossfade (no item creation, no pan slide).
    function showLine(idx) {
        const slotA = lyricSlots.itemAt(0);
        const slotB = lyricSlots.itemAt(1);
        if (!slotA || !slotB) {
            return;
        }
        const front = slotA.front ? slotA : slotB;
        const back = slotA.front ? slotB : slotA;
        if (front.lineIndex === idx) {
            return;
        }
        back.lineIndex = idx;
        back.front = true;
        front.front = false;
        back.enter();
        front.leave();
    }

    function preload(slot) {
        if (!slot.front) {
            slot.lineIndex = root.shownLineIndex + 1;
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

            Repeater {
                id: lyricSlots
                model: 2

                delegate: Item {
                    id: slot

                    property int lineIndex: -1
                    required property int index
                    property bool front: index === 0
                    property bool panAnimated: false
                    readonly property var line: (lineIndex >= 0 && lineIndex < root.backend.lines.length)
                        ? root.backend.lines[lineIndex]
                        : null

                    width: lyricViewport.width
                    height: lyricViewport.height
                    opacity: 0
                    Component.onCompleted: opacity = front ? 1 : 0
                    visible: root.showWordLyrics && opacity > 0.002

                    function enter() {
                        leaveAnim.stop();
                        slot.panAnimated = false;
                        panSettle.restart();
                        enterAnim.restart();
                    }
                    function leave() {
                        enterAnim.stop();
                        leaveAnim.restart();
                    }

                    onLineIndexChanged: {
                        slot.panAnimated = false;
                        panSettle.restart();
                    }

                    Timer {
                        id: panSettle
                        interval: 120
                        onTriggered: slot.panAnimated = true
                    }

                    ParallelAnimation {
                        id: enterAnim
                        NumberAnimation { target: slot; property: "opacity"; to: 1; duration: 180; easing.type: Easing.OutCubic }
                        NumberAnimation { target: slot; property: "y"; from: 6; to: 0; duration: 260; easing.type: Easing.OutCubic }
                    }

                    SequentialAnimation {
                        id: leaveAnim
                        ParallelAnimation {
                            NumberAnimation { target: slot; property: "opacity"; to: 0; duration: 160; easing.type: Easing.OutCubic }
                            NumberAnimation { target: slot; property: "y"; to: -6; duration: 220; easing.type: Easing.OutCubic }
                        }
                        ScriptAction { script: root.preload(slot) }
                    }

                    Item {
                        id: wordTrackWrapper
                        anchors.verticalCenter: parent.verticalCenter
                        height: wordLine.contentHeight + 10
                        width: wordLine.contentWidth

                        x: {
                            if (wordLine.contentWidth <= lyricViewport.width) {
                                return (lyricViewport.width - wordLine.contentWidth) * 0.5;
                            }
                            const focusCenter = wordLine.activeWordX + wordLine.activeWordWidth * 0.5;
                            const desired = (lyricViewport.width * 0.45) - focusCenter;
                            const minX = lyricViewport.width - wordLine.contentWidth;
                            return Math.max(minX, Math.min(0, desired));
                        }
                        Behavior on x {
                            enabled: slot.panAnimated
                            NumberAnimation { duration: 420; easing.type: Easing.OutCubic }
                        }

                        opacity: root.backend.isPlaying ? 1.0 : 0.60
                        Behavior on opacity { NumberAnimation { duration: 200 } }

                        SpicyWordLine {
                            id: wordLine
                            anchors.verticalCenter: parent.verticalCenter
                            tokens: slot.line ? slot.line.tokens : []
                            displayPosNs: root.backend.displayPosNs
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
                            glowStrength: 0.9
                            sungGlow: 0.32
                            glowRadius: 8
                            motion: 0.85
                        }
                    }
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
