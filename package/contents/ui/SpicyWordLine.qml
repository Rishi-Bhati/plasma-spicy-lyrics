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
        // If between words on the active line, anchor to the last lit word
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

            width: baseLabel.implicitWidth + (modelData.hasSpaceAfter ? sharedSpaceMetric.implicitWidth : 0)
            height: baseLabel.implicitHeight

            y: isSingingNow ? (root.singleLine ? -0.8 : -1.5) : 0
            scale: isSingingNow ? (root.singleLine ? 1.035 : 1.05) : 1.0
            transformOrigin: Item.Center

            Behavior on y {
                NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
            }

            // Use Qt SDF text rendering (default) so subpixel sweep/scale/pan stay silky-smooth
            Text {
                id: baseLabel
                text: wordItem.modelData.text
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                color: root.baseColor
            }

            Item {
                id: sweepClip
                clip: true
                width: baseLabel.implicitWidth * wordItem.progress
                height: baseLabel.implicitHeight

                Text {
                    id: litLabel
                    text: wordItem.modelData.text
                    font.pixelSize: root.fontSize
                    font.weight: root.fontWeight
                    color: wordItem.isSingingNow
                        ? Qt.tint(root.litColor, Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.20))
                        : root.litColor
                }
            }

            // Soft aura only in popup (not taskbar), fading via opacity with no mid-word Loader churn
            MultiEffect {
                visible: root.enableGlow && root.lineActive && !root.singleLine
                anchors.fill: sweepClip
                source: sweepClip
                opacity: wordItem.isSingingNow ? 0.72 : 0.0
                shadowEnabled: true
                shadowColor: root.accentColor
                shadowBlur: 0.8
                shadowHorizontalOffset: 0
                shadowVerticalOffset: 0
                Behavior on opacity {
                    NumberAnimation { duration: 180 }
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
