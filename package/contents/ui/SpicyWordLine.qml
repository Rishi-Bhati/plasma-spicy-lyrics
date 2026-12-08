import QtQuick
import QtQuick.Effects

// Karaoke lyric line in the spirit of Beautiful Lyrics:
//  - every word is split into letters positioned from real font advances (kerning preserved)
//  - a soft white sweep lights the letters one by one (eased, no hard clip edge)
//  - each letter lifts / swells on its own smooth curve and settles gracefully, so the
//    motion travels through the word as a wave instead of the whole word popping
//  - scale is applied per letter around its baseline, so nothing grows into its neighbours
//  - one aligned blur halo per glowing word (no offset ghost copies)
// All motion is a pure function of displayPosNs: no Behaviors, no timers, no snapping.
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
    // Build per-letter items even while the line is idle, so activating it needs no rebuild
    property bool splitLetters: lineActive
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

    property real activeWordX: 0
    property real activeWordWidth: 0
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
    // Soft swell: 0 -> 1 (at ~0.4) -> 0, zero slope at both ends (spring-like settle)
    function swell(a) {
        if (a <= 0 || a >= 1) {
            return 0;
        }
        const s = Math.sin(Math.PI * a);
        return s * s * Math.exp(-2 * a) * 2.4606;
    }
    function mixColor(a, b, t) {
        return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t);
    }

    // Scripts that need shaping (combining marks, RTL, Indic, Thai, emoji, ...) stay whole.
    readonly property var complexScript: /[̀-ͯ҃-҉֑-ࣿऀ-෿฀-࿿က-႟ᄀ-ᇿក-៿᪰-᫿᷀-᷿‌‍⃐-⃿︀-️︠-︯\uD800-\uDFFF]/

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
            const split = text.length > 0 && !root.complexScript.test(text);
            const units = [];
            if (split) {
                let prev = 0;
                for (let c = 0; c < text.length; c++) {
                    const next = fm.advanceWidth(text.substring(0, c + 1));
                    units.push({ ch: text.charAt(c), x: prev, w: Math.max(0, next - prev) });
                    prev = next;
                }
            } else {
                units.push({ ch: text, x: 0, w: textW });
            }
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
                split: split,
                n: units.length,
                units: units,
                whole: [{ ch: text, x: 0, w: textW }],
                textW: textW,
                width: textW + (tk.hasSpaceAfter ? spaceW : 0),
                height: metricsHeight
            });
        }
        return out;
    }

    function container() {
        return singleLine ? singleRepeater : flowRepeater;
    }

    function updateActiveBounds() {
        if (typeof container !== "function") {
            return;
        }
        const rep = container();
        if (!rep || rep.count === 0) {
            return;
        }
        const idx = Math.max(0, Math.min(rep.count - 1, activeIndex));
        const item = rep.itemAt(idx);
        if (item) {
            root.activeWordX = item.x;
            root.activeWordWidth = item.width;
        }
    }

    function updateCenters() {
        if (typeof container !== "function") {
            return;
        }
        const rep = container();
        const out = [];
        for (let i = 0; rep && i < rep.count; i++) {
            const item = rep.itemAt(i);
            out.push(item ? item.x + item.width * 0.5 : 0);
        }
        root.wordCenters = out;
        updateActiveBounds();
    }

    onActiveIndexChanged: updateActiveBounds()
    onWordsChanged: Qt.callLater(updateCenters)
    onContentWidthChanged: Qt.callLater(updateCenters)

    Component {
        id: wordDelegate

        Item {
            id: word
            required property var modelData
            required property int index

            readonly property var d: modelData
            readonly property bool animated: root.lineActive
            readonly property bool lettered: root.splitLetters && d.split
            readonly property int n: lettered ? d.n : 1
            readonly property double dur: d.endNs - d.startNs
            readonly property double sweepDur: d.sweepNs
            readonly property double waveDur: Math.max(sweepDur * 1.2, root.minWaveNs + n * 40000000)
            readonly property double settleNs: Math.max(waveDur, dur + root.glowReleaseNs)
            // Time since the word started, clamped so finished / future words stop changing.
            readonly property double t: Math.max(-1, Math.min(root.pos - d.startNs, settleNs + 1))

            readonly property real progress: root.clamp01(t / sweepDur)
            readonly property real eased: root.glide(progress)
            // Light front (centre of the soft edge) and motion wave, both measured in letters.
            // Starts just before letter 0 and reaches letter n-1 cleanly at progress = 1.
            readonly property real sweep: eased * (n - 1 + root.sweepEdge) - root.sweepEdge * 0.5
            readonly property real wave: root.glide(t / waveDur) * (n - 1 + root.waveWidth)
            // Long, held words get a bigger float (Beautiful Lyrics "emphasis")
            readonly property real amp: root.motion * (0.55 + 0.45 * root.clamp01((dur - 250000000) / 900000000))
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

            // Aligned halo: blurred copies of exactly these letters, drawn behind them.
            // A tight inner bloom gives the bright white edge, a wide one the soft aura.
            Loader {
                anchors.fill: letters
                active: word.glow > 0.004
                sourceComponent: Item {
                    MultiEffect {
                        anchors.fill: parent
                        source: letters
                        autoPaddingEnabled: true
                        blurEnabled: true
                        blur: 1.0
                        blurMax: root.glowRadius * 2
                        opacity: Math.min(1, word.glow * root.glowStrength)
                    }
                    MultiEffect {
                        anchors.fill: parent
                        source: letters
                        autoPaddingEnabled: true
                        blurEnabled: true
                        blur: 1.0
                        blurMax: Math.max(3, Math.round(root.glowRadius * 0.5))
                        opacity: Math.min(1, word.glow * root.glowStrength * 0.85)
                    }
                }
            }

            Item {
                id: letters
                width: word.d.textW
                height: word.height

                Repeater {
                    model: word.lettered ? word.d.units : word.d.whole

                    delegate: Item {
                        id: unit
                        required property var modelData
                        required property int index

                        readonly property bool sweepMode: word.animated && !word.lettered
                        readonly property real lit: word.animated
                            ? (word.lettered ? root.smooth((word.sweep - index) / root.sweepEdge + 0.5) : 0)
                            : (root.isPastLine ? 1 : 0)
                        readonly property real phase: word.animated
                            ? root.clamp01((word.wave - index) / root.waveWidth)
                            : (root.isPastLine ? 1 : 0)
                        readonly property real bump: root.swell(phase)

                        x: modelData.x
                        width: modelData.w
                        height: word.height
                        y: -root.fontSize * (root.restLift * root.motion * root.smooth(phase) + root.peakLift * word.amp * bump)
                        scale: 1 + root.peakScale * word.amp * bump
                        transformOrigin: Item.Bottom

                        Text {
                            text: unit.modelData.ch
                            renderType: Text.QtRendering
                            font.family: root.fontFamily
                            font.pixelSize: root.fontSize
                            font.weight: root.fontWeight
                            color: root.mixColor(root.baseColor, root.litColor, unit.lit)
                        }

                        // Unsplittable words (complex scripts): soft two-step gradient sweep
                        Item {
                            visible: unit.sweepMode && word.progress > 0
                            clip: true
                            height: parent.height
                            width: Math.max(0, word.eased * (unit.width + root.fontSize) - root.fontSize * 0.5)
                            opacity: 0.55
                            Text {
                                text: unit.modelData.ch
                                renderType: Text.QtRendering
                                font.family: root.fontFamily
                                font.pixelSize: root.fontSize
                                font.weight: root.fontWeight
                                color: root.litColor
                            }
                        }
                        Item {
                            visible: unit.sweepMode && word.progress > 0
                            clip: true
                            height: parent.height
                            width: Math.max(0, word.eased * (unit.width + root.fontSize) - root.fontSize)
                            Text {
                                text: unit.modelData.ch
                                renderType: Text.QtRendering
                                font.family: root.fontFamily
                                font.pixelSize: root.fontSize
                                font.weight: root.fontWeight
                                color: root.litColor
                            }
                        }
                    }
                }
            }
        }
    }

    Row {
        id: singleRow
        visible: root.singleLine
        spacing: 0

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
        layoutDirection: Qt.LeftToRight
        flow: Flow.LeftToRight

        Repeater {
            id: flowRepeater
            model: !root.singleLine ? root.words : []
            delegate: wordDelegate
        }
    }
}
