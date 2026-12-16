import QtQuick

// Karaoke lyric line in the spirit of Beautiful Lyrics:
//  - a soft white sweep lights the letters one by one (eased, no hard clip edge)
//  - each letter lifts / swells on its own smooth curve and settles gracefully, so the
//    motion travels through the word as a wave instead of the whole word popping
//  - a soft halo around the words that are sung
// All motion is a pure function of displayPosNs: no Behaviors, no timers, no snapping.
//
// A word at rest is a plain Text. The words of the active line (and its neighbours, see
// `prepared`) are captured once as a texture, and shaders/word.frag does all of the above with
// it. Per frame that costs a handful of numbers for the one or two words that are moving.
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
    // Have the textures ready while the line is still idle, so activating it costs nothing
    property bool prepared: lineActive
    // 0..1 master fade for the halo (lets the popup fade glow out instead of popping it)
    property real glowLevel: 1.0

    // Look & feel
    property real glowStrength: 0.95 // halo opacity at the peak of a word
    property real sungGlow: 0.30     // halo kept on words that have been sung
    property int glowRadius: 10      // blur radius of the halo in px
    property real motion: 1.0        // multiplier for lift / swell amplitude

    // Motion tuning (font-relative where it matters)
    readonly property real sweepEdge: 1.6    // softness of the light front, in letters
    readonly property real waveWidth: 3.5     // how many letters move together
    readonly property real restLift: 0.02     // em a sung letter stays raised
    readonly property real peakLift: 0.05     // em of extra float while singing
    readonly property real peakScale: 0.025   // extra scale at the top of the swell
    readonly property double minWaveNs: 700000000
    readonly property double glowAttackNs: 280000000
    readonly property double glowReleaseNs: 1100000000
    readonly property double maxTailNs: 120000000 // how far the light may glide into a pause

    // Word centres (x) after layout, used for a continuous focus point
    property var wordCenters: []
    // Glides at a steady pace from one word's centre to the next between their start times,
    // so a scrolling line drifts calmly instead of hopping word to word.
    readonly property real focusX: {
        const c = wordCenters;
        if (!c || c.length === 0 || !tokens || tokens.length !== c.length) {
            return 0;
        }
        const i = activeIndex;
        if (i < 0) {
            return c[0];
        }
        if (i >= c.length - 1) {
            return c[c.length - 1];
        }
        const s0 = Number(tokens[i].startNs || 0);
        const s1 = Number(tokens[i + 1].startNs || s0);
        const f = s1 > s0 ? clamp01((displayPosNs - s0) / (s1 - s0)) : 1;
        return c[i] + (c[i + 1] - c[i]) * f;
    }
    readonly property real contentWidth: singleLine ? singleRow.implicitWidth : multiFlow.implicitWidth
    readonly property real contentHeight: singleLine ? singleRow.implicitHeight : multiFlow.implicitHeight

    // Time as seen by the words. Constant for inactive lines so they cost nothing per frame.
    readonly property double pos: lineActive ? displayPosNs : (isPastLine ? 1e18 : -1e18)

    readonly property int activeIndex: {
        if (!lineActive || !tokens) {
            return -1;
        }
        let idx = -1;
        for (let i = 0; i < tokens.length; i++) {
            if (Number(tokens[i].startNs || 0) <= displayPosNs) {
                idx = i;
            } else {
                break;
            }
        }
        return idx;
    }

    readonly property var words: buildWords(tokens, fm.height, fm.font.pixelSize, fm.font.weight, fm.font.family)

    implicitWidth: contentWidth
    implicitHeight: contentHeight

    FontMetrics {
        id: fm
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.weight: root.fontWeight
    }

    // ---- math helpers -------------------------------------------------------
    function clamp01(x) {
        return x <= 0 ? 0 : (x >= 1 ? 1 : x);
    }
    function smooth(x) {
        const t = clamp01(x);
        return t * t * (3 - 2 * t);
    }
    // Calm glide: steady pace across the word, then gently settles at the end (C1, zero end speed).
    function glide(x) {
        const p = clamp01(x);
        return p < 0.78 ? 1.1236 * p : 1 - 2.5536 * (1 - p) * (1 - p);
    }

    readonly property var rtlScript: /[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufefc]/
    // Like a paragraph of text: the first word with letters decides
    readonly property bool rightToLeft: {
        const first = (tokens || []).find(t => /[A-Za-z\u00c0-\u1fff\u3040-\uffff]/.test(String(t.text || "")));
        return first !== undefined && rtlScript.test(first.text);
    }

    function buildWords(toks, metricsHeight) {
        const out = [];
        if (!toks) {
            return out;
        }
        const spaceW = fm.advanceWidth(" ");
        for (let i = 0; i < toks.length; i++) {
            const tk = toks[i];
            const text = String(tk.text || "");
            const textW = fm.advanceWidth(text);
            const startNs = Number(tk.startNs || 0);
            const endNs = Math.max(startNs + 1, Number(tk.endNs || startNs + 1));
            // Let the light settle a little into the following pause instead of halting
            // exactly on the word end.
            const nextStart = (i + 1 < toks.length) ? Number(toks[i + 1].startNs || endNs) : endNs + root.maxTailNs;
            const tailNs = Math.max(0, Math.min(nextStart - endNs, (endNs - startNs) * 0.2, root.maxTailNs));
            out.push({
                text: text,
                startNs: startNs,
                endNs: endNs,
                sweepNs: endNs - startNs + tailNs,
                n: Math.max(1, text.length),
                rtl: root.rtlScript.test(text),
                textW: textW,
                width: textW + (tk.hasSpaceAfter ? spaceW : 0),
                height: metricsHeight
            });
        }
        return out;
    }

    function updateCenters() {
        const rep = singleLine ? singleRepeater : flowRepeater;
        const out = [];
        for (let i = 0; rep && i < rep.count; i++) {
            const item = rep.itemAt(i);
            out.push(item ? item.x + item.width * 0.5 : 0);
        }
        root.wordCenters = out;
    }

    onWordsChanged: Qt.callLater(updateCenters)
    onContentWidthChanged: Qt.callLater(updateCenters)

    Component {
        id: wordDelegate

        Item {
            id: word
            required property var modelData

            readonly property var d: modelData
            readonly property bool animated: root.lineActive || (root.prepared && root.glowLevel > 0)
            // Never ask an item for its `visible`: these lines live in a layer, hidden themselves
            readonly property bool shaded: animated && sung.status === Loader.Ready
            readonly property double dur: d.endNs - d.startNs
            readonly property double waveDur: Math.max(d.sweepNs * 1.2, root.minWaveNs + d.n * 40000000)
            readonly property double settleNs: Math.max(waveDur, dur + root.glowReleaseNs)
            // Time since the word started, clamped so finished / future words stop changing.
            readonly property double t: Math.max(-1, Math.min(root.pos - d.startNs, settleNs + 1))

            readonly property real glow: {
                if (!root.enableGlow || root.glowLevel <= 0 || t <= 0) {
                    return 0;
                }
                const attack = root.smooth(t / root.glowAttackNs);
                const release = 1 - root.smooth((t - dur) / root.glowReleaseNs);
                return root.glowLevel * Math.max(attack * release, root.sungGlow * attack);
            }

            width: d.width
            height: d.height
            readonly property real textX: root.rightToLeft ? d.width - d.textW : 0 // the space comes after

            Text {
                visible: !word.shaded
                x: word.textX
                text: word.d.text
                textFormat: Text.PlainText
                renderType: Text.QtRendering
                font: fm.font
                color: root.isPastLine ? root.litColor : root.baseColor
                y: root.isPastLine ? -root.fontSize * root.restLift * root.motion : 0
            }

            Loader {
                id: sung
                active: root.prepared && word.d.text !== ""
                visible: word.shaded
                x: word.textX - root.pad // with room for the halo and the lift
                y: -root.pad
                sourceComponent: ShaderEffect {
                    id: effect
                    width: Math.ceil(word.d.textW) + 2 * root.pad
                    height: Math.ceil(word.d.height) + 2 * root.pad

                    // Starts just before letter 0 and reaches the last letter cleanly at the end.
                    readonly property real sweep: root.glide(word.t / word.d.sweepNs) * (word.d.n - 1 + root.sweepEdge)
                        - root.sweepEdge * 0.5
                    readonly property real wave: root.glide(word.t / word.waveDur) * (word.d.n - 1 + root.waveWidth)
                    readonly property real sweepEdge: root.sweepEdge
                    readonly property real waveWidth: root.waveWidth
                    // Long, held words get a bigger float (Beautiful Lyrics "emphasis")
                    readonly property real amp: root.motion
                        * (0.55 + 0.45 * root.clamp01((word.dur - 250000000) / 900000000))
                    readonly property real restLift: root.fontSize * root.restLift * root.motion
                    readonly property real peakLift: root.fontSize * root.peakLift * amp
                    readonly property real swell: root.peakScale * amp
                    readonly property real glow: Math.min(1, word.glow * root.glowStrength)
                    readonly property real glowRadius: root.glowRadius
                    readonly property real letters: word.d.n
                    readonly property real direction: word.d.rtl ? -1 : 1
                    readonly property real pad: root.pad
                    readonly property real texelsPerPx: root.textureScale
                    readonly property size size: Qt.size(width, height)
                    readonly property color baseColor: root.baseColor
                    readonly property color litColor: root.litColor
                    readonly property Item source: glyphs

                    fragmentShader: Qt.resolvedUrl("shaders/word.frag.qsb")

                    Item {
                        id: glyphs
                        width: effect.width
                        height: effect.height
                        visible: false
                        layer.enabled: true
                        layer.mipmap: true
                        layer.smooth: true
                        layer.textureSize: Qt.size(Math.ceil(width * root.textureScale), Math.ceil(height * root.textureScale))
                        Text {
                            x: root.pad
                            y: root.pad
                            text: word.d.text
                            textFormat: Text.PlainText
                            renderType: Text.QtRendering
                            font: fm.font
                            color: "#ffffff"
                        }
                    }
                }
            }
        }
    }

    // Small type is captured at twice the size: it lands between pixels when it moves.
    readonly property real textureScale: Screen.devicePixelRatio * (fontSize < 32 ? 2 : 1)
    readonly property int pad: Math.ceil(glowRadius * 1.5) + 2

    Row {
        id: singleRow
        visible: root.singleLine
        spacing: 0
        layoutDirection: root.rightToLeft ? Qt.RightToLeft : Qt.LeftToRight

        Repeater {
            id: singleRepeater
            model: root.singleLine ? root.words : []
            delegate: wordDelegate
        }
    }

    Flow {
        id: multiFlow
        visible: !root.singleLine
        width: root.maxWidth
        spacing: 0
        layoutDirection: root.rightToLeft ? Qt.RightToLeft : Qt.LeftToRight

        Repeater {
            id: flowRepeater
            model: !root.singleLine ? root.words : []
            delegate: wordDelegate
        }
    }
}
