import QtQuick
import QtQuick.Shapes
import "ChalkEngine.js" as Chalk

// "Chalk" full-screen theme: hand-lettered words in pastel chalk on a black
// board, in one to three colors picked from the album cover. Every word snaps
// into an exaggerated pose on its beat (tall, peeling, bent, sprinting, ...), and
// words with a clear meaning act it out ("fall" drops, "love" beats), some with
// a small doodle. Lines take turns with the colors like different voices; backing
// vocals in parentheses use another one. Motion is drawn at 12 poses a second,
// like hand animation.
//
// ChalkEngine.js makes the strokes (drawings in ChalkDoodles.js) and
// shaders/chalk.frag turns them into chalk.
Item {
    id: root

    required property var backend
    property bool controlsActive: true
    property bool inInterlude: false

    signal closeRequested()
    signal wakeRequested()

    function wakeControls() {
        wakeRequested();
    }

    // 1-3 of the seven pastels in ChalkEngine.js, matched to the album cover.
    property var voices: Chalk.DEFAULT_COLORS
    readonly property color white: "#f4f1ea"

    readonly property bool showStatus: backend.lines.length === 0
    readonly property string statusText: {
        if (!backend.hasTrack) {
            return backend.spotifyAuthNeeded
                ? i18n("Authorize Spotify in Widget Settings")
                : i18n("Play a song to see lyrics");
        }
        if (backend.offline) return i18n("Network lost - will retry when reconnected");
        if (backend.retrying || backend.alt === "getting") return i18n("Fetching lyrics");
        return i18n("No synced lyrics yet");
    }

    // ---- phrases -------------------------------------------------------------
    // Lettering a line is done once and kept until the lyrics change.
    property var phraseCache: ({})

    FontMetrics {
        id: plainMetrics
        font.pixelSize: 100
        font.weight: Font.Medium
    }
    function measure(text) { // width in cap heights, for scripts without chalk letters
        return plainMetrics.advanceWidth(text) / 100;
    }

    function phrasesOf(lineIndex) {
        if (lineIndex < 0 || lineIndex >= backend.lines.length) {
            return [];
        }
        if (!phraseCache[lineIndex]) {
            phraseCache[lineIndex] = Chalk.makePhrases(backend.lines[lineIndex], lineIndex, measure);
        }
        return phraseCache[lineIndex];
    }

    // The phrase being sung. A line with nothing to draw (only
    // punctuation or notes) keeps the previous one on the board.
    function currentPhrase(pos) {
        let li = backend.activeLineIndex;
        while (li >= 0 && phrasesOf(li).length === 0) {
            li--;
        }
        if (li < 0) {
            return null;
        }
        const list = phrasesOf(li);
        let pi = 0;
        while (pi + 1 < list.length && list[pi + 1].start <= pos) {
            pi++;
        }
        return { line: li, part: pi, cur: list[pi] };
    }

    // Reads the cover at thumbnail size to choose `voices`. Sits behind the board.
    Canvas {
        id: coverSampler
        width: 48
        height: 48
        renderStrategy: Canvas.Immediate
        readonly property string url: String(root.backend.coverUrl || "")
        property string loading: ""

        function load() {
            if (!available) {
                return;
            }
            if (loading !== "" && loading !== url) {
                unloadImage(loading);
            }
            loading = url;
            if (url === "") {
                root.voices = Chalk.DEFAULT_COLORS;
            } else if (isImageLoaded(url)) {
                requestPaint();
            } else {
                loadImage(url);
            }
        }
        onUrlChanged: load()
        onAvailableChanged: load()
        onImageLoaded: {
            if (url === "" || isImageError(url)) {
                root.voices = Chalk.DEFAULT_COLORS;
            } else if (isImageLoaded(url)) {
                requestPaint();
            }
        }
        onPaint: {
            if (url === "" || !isImageLoaded(url)) {
                return;
            }
            const ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            ctx.drawImage(url, 0, 0, width, height);
            root.voices = Chalk.pickColors(ctx.getImageData(0, 0, width, height).data);
        }
    }
    onVoicesChanged: redraw(true)

    // ---- redraw only when the pose changes -------------------------------------
    // The lyric clock ticks every display frame; this collapses it to 12 steps a
    // second, restarted on every syllable so words still land exactly on time.
    property var strokes: []
    property string drawnKey: ""
    property double drawnPos: 0
    property real grainSeed: 0

    function redraw(force) {
        if (width < 1 || height < 1) {
            return;
        }
        const pos = backend.displayPosNs;
        // The clock is corrected against the player and can step back a few ms;
        // redrawing then would flash the previous pose or word for one frame.
        if (!force && backend.isPlaying && pos < drawnPos && drawnPos - pos < 250000000) {
            return;
        }
        drawnPos = pos;
        const step = Math.floor(pos / Chalk.STEP);
        let key, now = null, wordless = inInterlude;
        if (!showStatus && !wordless) {
            now = currentPhrase(pos);
            // Waiting for the first line of the song counts as one too.
            wordless = !now && backend.lines[0].timeNs - pos > 1500000000;
        }
        if (showStatus) {
            key = "s" + statusText;
        } else if (wordless) {
            key = "i" + step;
        } else {
            if (!now) {
                key = "-";
            } else {
                const wi = Chalk.wordAt(now.cur, pos);
                const hit = Chalk.lastHit(now.cur.words[wi], pos);
                key = now.line + "." + now.part + "." + wi + "." + hit + "." + Math.floor((pos - hit) / Chalk.STEP);
            }
        }
        if (!force && key === drawnKey) {
            return;
        }
        drawnKey = key;
        grainSeed = Math.floor(step / 2) % 64;
        if (showStatus) {
            strokes = Chalk.notice(statusText, width, height, String(white), measure);
        } else if (wordless) {
            strokes = Chalk.interlude(step, width, height, voices);
        } else {
            strokes = now ? Chalk.scene(now.cur, pos, width, height, voices) : [];
        }
    }

    Connections {
        target: root.backend
        function onDisplayPosNsChanged() { root.redraw(false); }
        function onActiveLineIndexChanged() { root.redraw(false); }
        function onLinesChanged() {
            root.phraseCache = {};
            root.redraw(true);
        }
    }
    onStatusTextChanged: redraw(false)
    onShowStatusChanged: redraw(false)
    onInInterludeChanged: redraw(false)
    onWidthChanged: redraw(true)
    onHeightChanged: redraw(true)
    Component.onCompleted: redraw(true)

    Rectangle {
        anchors.fill: parent
        color: "#000000"
    }

    component ChalkEffect: ShaderEffect {
        readonly property real dpr: Screen.devicePixelRatio
        property real seed: root.grainSeed
        property real radius: 4 // how far the edge crumbles, physical px
        property real grain: Math.max(1, root.height / 1000 * dpr)
        property size res: Qt.size(width * dpr, height * dpr)
        fragmentShader: Qt.resolvedUrl("shaders/chalk.frag.qsb")
    }

    // One drawn mark: chalk strokes, or a word in a normal font.
    component ChalkMark: Item {
        id: mark
        property var d
        anchors.fill: parent

        Shape {
            anchors.fill: parent
            visible: mark.d.path !== ""
            ShapePath {
                strokeColor: mark.d.color
                strokeWidth: mark.d.sw
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                PathSvg { path: mark.d.path }
            }
        }

        Text {
            id: plain
            visible: mark.d.text !== ""
            text: mark.d.text
            textFormat: Text.PlainText
            color: mark.d.color
            font.pixelSize: Math.max(1, Math.round(mark.d.px || 1))
            font.weight: Font.Medium
            renderType: Text.QtRendering
            x: (mark.d.x || 0) - width / 2
            y: (mark.d.y || 0) - height / 2
            transform: Matrix4x4 {
                readonly property real cr: Math.cos(mark.d.rot || 0)
                readonly property real sr: Math.sin(mark.d.rot || 0)
                readonly property real a: mark.d.sx || 1
                readonly property real b: mark.d.sy || 1
                readonly property real h: -(mark.d.shear || 0) * a
                readonly property real ox: plain.width / 2
                readonly property real oy: plain.height / 2
                readonly property real m11: cr * a
                readonly property real m12: cr * h - sr * b
                readonly property real m21: sr * a
                readonly property real m22: sr * h + cr * b
                matrix: Qt.matrix4x4(m11, m12, 0, ox - m11 * ox - m12 * oy,
                                     m21, m22, 0, oy - m21 * ox - m22 * oy,
                                     0, 0, 1, 0, 0, 0, 0, 1)
            }
        }
    }

    // Everything drawn with chalk, flattened into textures for the shader: small
    // doodles with a fine grain, words (and big doodles) with a coarse one.
    component ChalkLayer: Item {
        id: sheet
        property bool fine: false
        property real crumble: 4
        readonly property var marks: root.strokes.filter(s => !!s.fine === fine)
        anchors.fill: parent
        layer.enabled: true
        layer.smooth: true
        layer.effect: ChalkEffect { radius: Math.max(2, sheet.crumble) * dpr }

        Repeater {
            model: sheet.marks.length
            delegate: ChalkMark {
                required property int index
                anchors.fill: parent
                d: sheet.marks[index] || ({ path: "", text: "", color: "#000000", sw: 1 })
            }
        }
    }

    ChalkLayer {
        fine: true
        crumble: root.height / 280
    }
    ChalkLayer {
        crumble: root.height / 96
    }

    // Transport: previous / play-pause / next, with a finer grain than the lyrics
    // so the small shapes stay readable. Shown while the mouse moves.
    Item {
        id: buttons
        readonly property real size: Math.max(34, root.height * 0.044)
        readonly property real cell: size * 2.2
        property int hovered: -1

        width: cell * 3
        height: cell
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Math.round(root.height * 0.06)
        opacity: root.controlsActive ? 1.0 : 0.0
        visible: opacity > 0.01
        enabled: root.controlsActive
        Behavior on opacity { NumberAnimation { duration: 350; easing.type: Easing.OutCubic } }

        Item {
            anchors.fill: parent
            layer.enabled: true
            layer.smooth: true
            layer.effect: ChalkEffect { radius: buttons.size * 0.075 * dpr }

            Repeater {
                model: 3
                delegate: Shape {
                    id: iconShape
                    required property int index
                    readonly property bool hot: buttons.hovered === index
                    anchors.fill: parent
                    ShapePath {
                        strokeColor: iconShape.hot ? root.voices[0] : root.white
                        strokeWidth: buttons.size * 0.12
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathSvg {
                            path: Chalk.icon(iconShape.index === 0 ? "prev" : iconShape.index === 2 ? "next"
                                    : root.backend.isPlaying ? "pause" : "play",
                                buttons.size * (iconShape.hot ? 1.2 : 1),
                                buttons.cell * (iconShape.index + 0.5), buttons.cell / 2)
                        }
                    }
                }
            }
        }

        Repeater {
            model: 3
            delegate: MouseArea {
                required property int index
                width: buttons.cell
                height: buttons.cell
                x: buttons.cell * index
                hoverEnabled: true
                cursorShape: root.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                onContainsMouseChanged: {
                    if (containsMouse) {
                        buttons.hovered = index;
                    } else if (buttons.hovered === index) {
                        buttons.hovered = -1;
                    }
                }
                onClicked: {
                    root.wakeControls();
                    if (index === 0) {
                        root.backend.previousTrack();
                    } else if (index === 1) {
                        root.backend.playPause();
                    } else {
                        root.backend.nextTrack();
                    }
                }
            }
        }
    }
}
