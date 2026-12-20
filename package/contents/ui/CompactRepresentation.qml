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

    // White, unless the panel is light
    readonly property color ink: Kirigami.Theme.textColor.hslLightness < 0.5 ? Kirigami.Theme.textColor : "#ffffff"
    function inkAlpha(alpha) {
        return Qt.rgba(ink.r, ink.g, ink.b, alpha);
    }

    readonly property bool isIdle: !backend.hasTrack
    readonly property bool shouldHide: Plasmoid.configuration.hideWhenIdle && isIdle
    readonly property int fixedWidth: shouldHide ? 0 : Plasmoid.configuration.panelWidth
    readonly property int fontSizeCfg: Plasmoid.configuration.panelFontSize
    // "left" / "center" (default) / "right"; unknown or missing values fall back to center
    readonly property string textAlign: {
        const a = String(Plasmoid.configuration.panelTextAlign || "center");
        return (a === "left" || a === "right") ? a : "center";
    }
    readonly property bool alignLeft: textAlign === "left"
    readonly property bool alignRight: textAlign === "right"
    // Where the currently sung word sits (as a fraction of the viewport width) when a
    // word line is too wide to fit. Center keeps the existing 0.45 anchor; left/right
    // keep the sung word near that edge instead of in the middle.
    readonly property real focusAnchor: alignLeft ? 0.15 : (alignRight ? 0.85 : 0.45)

    // Can anybody see this? Nothing in here moves with the lyrics otherwise.
    readonly property bool live: visible && Window.window !== null && Window.window.visible
        && !(mainRoot.cinemaOpen && mainRoot.cinemaScreen === Screen.name)
    readonly property double posNs: live ? backend.displayPosNs : 0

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
        const lastTok = (curTokens && curTokens.length > 0) ? curTokens[curTokens.length - 1] : null;
        const lastStarted = !lastTok
            || posNs >= Math.max(lastTok.startNs, lastTok.endNs - 120000000);
        return (lastStarted && posNs >= next.timeNs - 140000000) ? idx + 1 : idx;
    }
    readonly property var currentLine: (shownLineIndex >= 0 && shownLineIndex < backend.lines.length)
        ? backend.lines[shownLineIndex]
        : null
    // ("music": the clock is still in the pause before the line that is already fading in)
    readonly property bool showWordLyrics: (backend.alt === "lyric" || backend.alt === "music") && currentLine !== null && currentLine.tokens && currentLine.tokens.length > 0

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
                        enterAnim.restart();
                    }
                    function leave() {
                        enterAnim.stop();
                        leaveAnim.restart();
                    }

                    ParallelAnimation {
                        id: enterAnim
                        NumberAnimation { target: slot; property: "opacity"; to: 1; duration: 280; easing.type: Easing.OutSine }
                        NumberAnimation { target: slot; property: "y"; from: 5; to: 0; duration: 420; easing.type: Easing.OutSine }
                    }

                    SequentialAnimation {
                        id: leaveAnim
                        ParallelAnimation {
                            NumberAnimation { target: slot; property: "opacity"; to: 0; duration: 240; easing.type: Easing.InOutSine }
                            NumberAnimation { target: slot; property: "y"; to: -5; duration: 320; easing.type: Easing.InOutSine }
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
                                if (root.alignLeft) {
                                    return 0;
                                }
                                if (root.alignRight) {
                                    return lyricViewport.width - wordLine.contentWidth;
                                }
                                return (lyricViewport.width - wordLine.contentWidth) * 0.5;
                            }
                            const desired = (lyricViewport.width * root.focusAnchor) - wordLine.focusX;
                            const minX = lyricViewport.width - wordLine.contentWidth;
                            return Math.max(minX, Math.min(0, desired));
                        }

                        opacity: root.backend.isPlaying ? 1.0 : 0.60
                        Behavior on opacity { NumberAnimation { duration: 200 } }

                        SpicyWordLine {
                            id: wordLine
                            anchors.verticalCenter: parent.verticalCenter
                            tokens: slot.line ? slot.line.tokens : []
                            displayPosNs: root.posNs
                            lineActive: true
                            isPastLine: false
                            singleLine: true
                            fontFamily: "Noto Sans"
                            fontSize: root.fontSizeCfg
                            fontWeight: Font.Bold
                            baseColor: root.inkAlpha(0.36)
                            litColor: root.ink
                            accentColor: "#ffffff"
                            enableGlow: true
                            glowStrength: 0.85
                            sungGlow: 0.5
                            glowRadius: 8
                            // "Lyric motion" setting: 0 = still letters, 100 = the full wave
                            motion: Math.max(0, Plasmoid.configuration.panelMotion) / 100
                        }
                    }
                }
            }

            Row {
                visible: !root.showWordLyrics
                anchors.verticalCenter: parent.verticalCenter
                // Same alignment choice as the word-by-word line above. Width is the
                // Row's own (dots + text), so pinning by x keeps the whole block
                // flush left/right instead of just the text inside it.
                x: {
                    if (root.alignLeft) {
                        return 0;
                    }
                    if (root.alignRight) {
                        return parent.width - width;
                    }
                    return (parent.width - width) * 0.5;
                }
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
                            color: root.ink
                            // On the lyric clock: an animation of its own would run at the full
                            // refresh rate of the screen
                            opacity: 0.625 - 0.375 * Math.cos((root.posNs / 1e9 - index * 0.18) * 2 * Math.PI / 0.96)
                        }
                    }
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, Math.max(40, lyricViewport.width - (backend.alt === "music" ? 26 : 0)))
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    font.family: "Noto Sans"
                    font.pixelSize: root.fontSizeCfg
                    font.weight: Font.DemiBold
                    color: root.inkAlpha(backend.hasTrack ? 0.90 : 0.55)
                    text: {
                        if (!backend.hasTrack) {
                            return "♪ Lyrics";
                        }
                        const trackLabel = backend.artist !== "" ? backend.title + " • " + backend.artist : backend.title;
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
