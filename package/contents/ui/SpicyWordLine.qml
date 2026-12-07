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
    property color baseColor: Qt.rgba(1, 1, 1, 0.36)
    property color litColor: "#ffffff"
    property color accentColor: "#1ed760"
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

            width: baseLabel.implicitWidth + (modelData.hasSpaceAfter ? sharedSpaceMetric.implicitWidth : 0)
            height: baseLabel.implicitHeight

            y: isSingingNow ? -1.8 : 0
            scale: isSingingNow ? 1.05 : 1.0
            transformOrigin: Item.Center

            Behavior on y {
                NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
            }

            Text {
                id: baseLabel
                text: wordItem.modelData.text
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                color: root.baseColor
                renderType: Text.NativeRendering
            }

            Item {
                id: sweepClip
                clip: true
                width: Math.round(baseLabel.implicitWidth * wordItem.progress)
                height: baseLabel.implicitHeight

                Text {
                    id: litLabel
                    text: wordItem.modelData.text
                    font.pixelSize: root.fontSize
                    font.weight: root.fontWeight
                    color: wordItem.isSingingNow
                        ? Qt.tint(root.litColor, Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.22))
                        : root.litColor
                    renderType: Text.NativeRendering
                }
            }

            // Lazy GPU glow only on the currently singing word
            Loader {
                active: root.enableGlow && wordItem.isSingingNow
                anchors.fill: sweepClip
                sourceComponent: MultiEffect {
                    source: sweepClip
                    opacity: 0.85
                    shadowEnabled: true
                    shadowColor: root.accentColor
                    shadowBlur: 0.85
                    shadowHorizontalOffset: 0
                    shadowVerticalOffset: 0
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
