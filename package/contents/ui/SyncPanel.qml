import QtQuick
import QtQuick.Controls
import org.kde.kirigami as Kirigami

// Live lyric-timing tool: lyric lines and words scroll past a fixed "now" playhead in real
// time. Fix the offset by dragging the lyrics, the wheel, the nudge buttons or Tap. The result
// is saved per song by the backend (setTrackOffset).
Rectangle {
    id: root

    required property var backend
    property bool compact: false
    property color accent: "#5ee6a0"

    signal closeRequested()
    signal interacted()

    // Closed most of the time, and then it must not cost anything
    readonly property double posNs: visible ? backend.displayPosNs : 0
    readonly property double posSecond: Math.floor(posNs / 1000000000)
    readonly property int activeIdx: backend.activeLineIndex
    readonly property int pad: compact ? 8 : 12
    property bool tapFlash: false

    implicitWidth: compact ? 320 : 640
    implicitHeight: content.implicitHeight + pad * 2
    radius: 6
    color: Qt.rgba(0.035, 0.04, 0.055, 0.95)
    border.width: 1
    border.color: Qt.rgba(1, 1, 1, 0.12)

    function nudge(ms) {
        root.interacted();
        backend.adjustOffset(ms);
    }

    function tap() {
        root.interacted();
        if (backend.tapSync().ok) {
            root.tapFlash = true;
            tapFlashTimer.restart();
        }
    }

    Timer {
        id: tapFlashTimer
        interval: 350
        onTriggered: root.tapFlash = false
    }

    // Swallow clicks so they don't reach the lyrics underneath; the wheel nudges.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onWheel: function(wheel) {
            wheelAcc.feed(wheel);
            wheel.accepted = true;
        }
    }

    QtObject {
        id: wheelAcc
        property real acc: 0
        function feed(wheel) {
            acc += wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.angleDelta.x;
            const step = (wheel.modifiers & Qt.ShiftModifier) ? 10
                : ((wheel.modifiers & Qt.ControlModifier) ? 250 : 50);
            while (Math.abs(acc) >= 120) {
                root.nudge(acc > 0 ? step : -step);
                acc += acc > 0 ? -120 : 120;
            }
        }
    }

    Column {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: root.pad
        spacing: root.pad

        // Header: label, offset readout, reset, close
        Item {
            width: parent.width
            height: 24

            Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: i18n("Timing")
                color: Qt.rgba(1, 1, 1, 0.6)
                font.family: "Noto Sans"
                font.pixelSize: root.compact ? 11 : 12
                font.weight: Font.DemiBold
                font.capitalization: Font.AllUppercase
                font.letterSpacing: 0.8
            }

            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    rightPadding: 6
                    text: backend.formatOffset(backend.offsetMs)
                    color: root.tapFlash || backend.offsetMs !== 0 ? root.accent : "#ffffff"
                    font.family: "Noto Sans Mono"
                    font.pixelSize: root.compact ? 15 : 18
                    font.weight: Font.Bold
                }

                Repeater {
                    model: [
                        { icon: "edit-undo-symbolic", tip: i18n("Reset this song"), action: "reset" },
                        { icon: "window-close-symbolic", tip: i18n("Close"), action: "close" }
                    ]
                    delegate: Rectangle {
                        id: iconBtn
                        required property var modelData
                        anchors.verticalCenter: parent.verticalCenter
                        width: 24
                        height: 24
                        radius: 4
                        enabled: modelData.action !== "reset" || backend.trackOffsetMs !== 0
                        opacity: enabled ? 1 : 0.35
                        color: Qt.rgba(1, 1, 1, iconMouse.containsMouse ? 0.14 : 0.0)
                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: iconBtn.modelData.icon
                            color: "#ffffff"
                        }
                        MouseArea {
                            id: iconMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (iconBtn.modelData.action === "reset") {
                                    root.interacted();
                                    backend.resetTrackOffset();
                                } else {
                                    root.closeRequested();
                                }
                            }
                        }
                        ToolTip.visible: iconMouse.containsMouse
                        ToolTip.text: modelData.tip
                        ToolTip.delay: 500
                    }
                }
            }
        }

        // ---- Live timeline -------------------------------------------------------------
        Rectangle {
            id: timeline
            width: parent.width
            height: root.compact ? 64 : 84
            radius: 4
            clip: true
            color: Qt.rgba(1, 1, 1, 0.035)
            border.width: 1
            border.color: dragArea.pressed ? Qt.rgba(1, 1, 1, 0.3) : Qt.rgba(1, 1, 1, 0.07)

            readonly property double windowNs: root.compact ? 6000000000 : 9000000000
            readonly property double nsPerPx: windowNs / Math.max(1, width)
            readonly property real center: width / 2
            readonly property real barY: height - (root.compact ? 14 : 18)

            // Everything keeps its place on this strip; only the strip moves.
            Item {
                id: strip
                x: timeline.center - root.posNs / timeline.nsPerPx
                height: parent.height

                // Second ticks
                Repeater {
                    model: Math.ceil(timeline.windowNs / 1000000000) + 2
                    delegate: Rectangle {
                        required property int index
                        x: (root.posSecond - Math.ceil(timeline.windowNs / 2000000000) + index) * 1000000000 / timeline.nsPerPx
                        y: timeline.height - 4
                        width: 1
                        height: 4
                        color: Qt.rgba(1, 1, 1, 0.16)
                    }
                }

                // Lyric lines (start marker + label) and their words (bars)
                Repeater {
                    model: root.visible ? backend.lines : []
                    delegate: lineMarkDelegate
                }
            }

            Component {
                id: lineMarkDelegate
                Item {
                    id: lineMark
                    required property var modelData
                    required property int index

                    readonly property bool near: modelData.endNs > root.posSecond * 1000000000 - timeline.windowNs
                        && modelData.timeNs < (root.posSecond + 1) * 1000000000 + timeline.windowNs
                    readonly property bool isActive: index === root.activeIdx
                    readonly property bool isPast: index < root.activeIdx

                    visible: near && modelData.text !== ""
                    x: modelData.timeNs / timeline.nsPerPx
                    height: timeline.height
                    width: Math.max(2, (modelData.endNs - modelData.timeNs) / timeline.nsPerPx)

                    Rectangle {
                        x: -1
                        width: 2
                        height: parent.height
                        color: lineMark.isActive ? root.accent : Qt.rgba(1, 1, 1, lineMark.isPast ? 0.22 : 0.5)
                    }

                    Text {
                        x: 6
                        y: 6
                        width: Math.max(0, Math.min((lineMark.modelData.nextTimeNs - lineMark.modelData.timeNs) / timeline.nsPerPx - 12, root.compact ? 170 : 260))
                        elide: Text.ElideRight
                        maximumLineCount: root.compact ? 1 : 2
                        wrapMode: Text.WordWrap
                        text: lineMark.modelData.text
                        textFormat: Text.PlainText
                        color: lineMark.isActive ? "#ffffff" : Qt.rgba(1, 1, 1, lineMark.isPast ? 0.3 : 0.65)
                        font.family: "Noto Sans"
                        font.pixelSize: root.compact ? 10 : 12
                        font.weight: lineMark.isActive ? Font.DemiBold : Font.Normal
                    }

                    // Word bars: each lights up when the lyric clock reaches it
                    Repeater {
                        model: lineMark.near ? lineMark.modelData.tokens : []
                        delegate: Rectangle {
                            required property var modelData
                            x: (modelData.startNs - lineMark.modelData.timeNs) / timeline.nsPerPx + 1
                            y: timeline.barY
                            width: Math.max(2, (modelData.endNs - modelData.startNs) / timeline.nsPerPx - 2)
                            height: root.compact ? 6 : 8
                            radius: 1
                            color: modelData.startNs <= root.posNs
                                ? (lineMark.isActive ? root.accent : Qt.rgba(1, 1, 1, 0.4))
                                : Qt.rgba(1, 1, 1, 0.14)
                        }
                    }
                }
            }

            // Playhead: where the audio is right now
            Rectangle {
                x: timeline.center - 1
                width: 2
                height: parent.height
                color: "#ffffff"
            }

            Text {
                anchors.centerIn: parent
                visible: backend.lines.length === 0
                text: i18n("No synced lyrics")
                color: Qt.rgba(1, 1, 1, 0.45)
                font.family: "Noto Sans"
                font.pixelSize: 11
            }

            // Drag the lyrics left/right; dragged right = they arrive later = smaller offset.
            MouseArea {
                id: dragArea
                anchors.fill: parent
                cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                property real startX: 0
                property int startOffset: 0
                onPressed: function(mouse) {
                    startX = mouse.x;
                    startOffset = backend.trackOffsetMs;
                    root.interacted();
                }
                onPositionChanged: function(mouse) {
                    if (!pressed) {
                        return;
                    }
                    const ms = startOffset - (mouse.x - startX) * timeline.nsPerPx / 1000000;
                    backend.setTrackOffset(Math.round(ms / 10) * 10);
                    root.interacted();
                }
                onWheel: function(wheel) {
                    wheelAcc.feed(wheel);
                    wheel.accepted = true;
                }
            }
        }

        // Nudge buttons + tap
        Row {
            id: controls
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 4

            readonly property var steps: root.compact ? [-100, -10, 0, 10, 100] : [-500, -100, -10, 0, 10, 100, 500]
            readonly property real btnW: root.compact ? 44 : 52

            Repeater {
                model: controls.steps
                delegate: Rectangle {
                    id: nb
                    required property int modelData
                    readonly property bool isTap: modelData === 0
                    width: isTap ? (root.compact ? 64 : 84) : controls.btnW
                    height: root.compact ? 26 : 30
                    radius: 4
                    color: isTap
                        ? (nbMouse.pressed ? Qt.lighter(root.accent, 1.2) : root.accent)
                        : Qt.rgba(1, 1, 1, nbMouse.pressed ? 0.24 : (nbMouse.containsMouse ? 0.14 : 0.07))
                    Behavior on color { ColorAnimation { duration: 80 } }

                    Text {
                        anchors.centerIn: parent
                        text: nb.isTap ? i18n("Tap") : ((nb.modelData > 0 ? "+" : "−") + Math.abs(nb.modelData))
                        color: nb.isTap ? "#05140c" : "#ffffff"
                        font.family: "Noto Sans"
                        font.pixelSize: root.compact ? 11 : 12
                        font.weight: nb.isTap ? Font.Bold : Font.DemiBold
                    }

                    MouseArea {
                        id: nbMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPressed: {
                            if (nb.isTap) {
                                root.tap();
                                return;
                            }
                            root.nudge(nb.modelData);
                            repeatTimer.interval = 420;
                            repeatTimer.start();
                        }
                        onReleased: repeatTimer.stop()
                        onCanceled: repeatTimer.stop()
                    }
                    Timer {
                        id: repeatTimer
                        repeat: true
                        onTriggered: { interval = 90; root.nudge(nb.modelData); }
                    }

                    ToolTip.visible: nbMouse.containsMouse && !nbMouse.pressed
                    ToolTip.text: nb.isTap ? i18n("Click when a line starts (T)")
                        : (nb.modelData > 0 ? i18n("Earlier") : i18n("Later"))
                    ToolTip.delay: 600
                }
            }
        }
    }
}
