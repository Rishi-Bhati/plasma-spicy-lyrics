import QtQuick
import QtQuick.Effects

Item {
    id: root

    property var tokens: []
    property double displayPosNs: 0
    property bool lineActive: false
    property bool isPastLine: false
    property int fontSize: 16
    property int fontWeight: Font.DemiBold
    property string fontFamily: "Noto Sans"
    property color baseColor: Qt.rgba(1, 1, 1, 0.32)
    property color litColor: "#ffffff"
    property color accentColor: "#ffffff"
    property bool singleLine: false
    property real maxWidth: 380
    property bool enableGlow: true

    property real activeWordX: 0
    property real activeWordWidth: 0
    readonly property real contentWidth: singleLine ? singleRow.implicitWidth : multiFlow.implicitWidth
    readonly property real contentHeight: singleLine ? singleRow.implicitHeight : multiFlow.implicitHeight

    implicitWidth: contentWidth
    implicitHeight: contentHeight

    Text {
        id: sharedSpaceMetric
        visible: false
        text: " "
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.weight: root.fontWeight
    }

    function wordProgress(token) {
        if (root.isPastLine) {
            return 1.0;
        }
        if (!root.lineActive) {
            return 0.0;
        }
        const s = Number(token.startNs || 0);
        const e = Number(token.endNs || s + 1);
        if (root.displayPosNs <= s) {
            return 0.0;
        }
        if (root.displayPosNs >= e) {
            return 1.0;
        }
        return (root.displayPosNs - s) / Math.max(1, e - s);
    }

    function updateActiveBounds() {
        const container = singleLine ? singleRow : multiFlow;
        if (!root.lineActive || !container) {
            return;
        }
        const children = container.children;
        for (let i = 0; i < children.length; i++) {
            const child = children[i];
            if (child && child.isSingingNow === true) {
                root.activeWordX = child.x;
                root.activeWordWidth = child.width;
                return;
            }
        }
        for (let j = children.length - 1; j >= 0; j--) {
            const c = children[j];
            if (c && c.progress !== undefined && c.progress > 0) {
                root.activeWordX = c.x;
                root.activeWordWidth = c.width;
                return;
            }
        }
        root.activeWordX = 0;
        root.activeWordWidth = 0;
    }

    onDisplayPosNsChanged: updateActiveBounds()
    onTokensChanged: Qt.callLater(updateActiveBounds)

    Component {
        id: wordDelegate

        Item {
            id: wordItem
            required property var modelData
            required property int index

            readonly property real progress: root.wordProgress(modelData)
            readonly property bool isSingingNow: root.lineActive && progress > 0.001 && progress < 0.999
            readonly property bool isLit: progress >= 0.999

            width: baseLabel.implicitWidth + (modelData.hasSpaceAfter ? sharedSpaceMetric.implicitWidth : 0)
            height: baseLabel.implicitHeight

            // Kinetic lift + pop on active word
            y: isSingingNow ? (root.singleLine ? -1.8 : -2.8) : 0
            scale: isSingingNow ? (root.singleLine ? 1.08 : 1.10) : 1.0
            transformOrigin: Item.Center

            Behavior on y {
                NumberAnimation { duration: 200; easing.type: Easing.OutBack; easing.overshoot: 1.4 }
            }
            Behavior on scale {
                NumberAnimation { duration: 200; easing.type: Easing.OutBack; easing.overshoot: 1.4 }
            }

            // Inner soft white halo (lightweight SDF)
            Text {
                visible: root.enableGlow && root.lineActive && (wordItem.isSingingNow || wordItem.isLit)
                text: wordItem.modelData.text
                font.family: root.fontFamily
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                color: "#ffffff"
                scale: wordItem.isSingingNow ? 1.06 : 1.02
                opacity: wordItem.isSingingNow ? 0.55 : (wordItem.isLit ? 0.24 : 0.0)
                Behavior on opacity { NumberAnimation { duration: 150 } }
            }

            // Outer soft white aura
            Text {
                visible: root.enableGlow && root.lineActive && wordItem.isSingingNow
                text: wordItem.modelData.text
                font.family: root.fontFamily
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                color: "#ffffff"
                scale: 1.12
                opacity: wordItem.isSingingNow ? 0.25 : 0.0
                Behavior on opacity { NumberAnimation { duration: 150 } }
            }

            // Unlit base word
            Text {
                id: baseLabel
                text: wordItem.modelData.text
                font.family: root.fontFamily
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                color: root.baseColor
            }

            // Left-to-right pure white karaoke sweep
            Item {
                id: sweepClip
                clip: true
                width: baseLabel.implicitWidth * wordItem.progress
                height: baseLabel.implicitHeight

                Text {
                    id: litLabel
                    text: wordItem.modelData.text
                    font.family: root.fontFamily
                    font.pixelSize: root.fontSize
                    font.weight: root.fontWeight
                    color: root.litColor
                }
            }

            // Radiant white bloom on active word in popup
            MultiEffect {
                visible: root.enableGlow && root.lineActive && !root.singleLine
                anchors.fill: sweepClip
                source: sweepClip
                opacity: wordItem.isSingingNow ? 1.0 : (wordItem.isLit ? 0.35 : 0.0)
                shadowEnabled: true
                shadowColor: "#ffffff"
                shadowBlur: 1.0
                shadowHorizontalOffset: 0
                shadowVerticalOffset: 0
                Behavior on opacity {
                    NumberAnimation { duration: 150 }
                }
            }
        }
    }

    Row {
        id: singleRow
        visible: root.singleLine
        spacing: 0

        Repeater {
            model: root.singleLine ? root.tokens : []
            delegate: wordDelegate
        }
    }

    Flow {
        id: multiFlow
        visible: !root.singleLine
        width: root.maxWidth
        spacing: 0
        layoutDirection: Qt.LeftToRight
        flow: Flow.LeftToRight

        Repeater {
            model: !root.singleLine ? root.tokens : []
            delegate: wordDelegate
        }
    }
}
