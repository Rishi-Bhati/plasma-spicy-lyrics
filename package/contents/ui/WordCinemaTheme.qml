import QtQuick
import QtQuick.Shapes
import "WordEngine.js" as Word

// "Word" full-screen theme: the song is typed into a word processor from 2003 on an
// old CRT monitor. The camera frames the line being typed and glides along
// with the cursor; now and then a long held word is misspelled first and corrected with
// the backspace key, and a proofreader marks spelling (red) and grammar (green) as it goes.
//
// `desk` is the simulated screen: a few hundred pixels high, drawn with bitmap fonts
// on whole pixels, captured at exactly that size and shown through shaders/crt.frag:
// the monitor, and the camera that films it.
// WordEngine.js plans the typing and the page layout, WordGrammar.js proofreads.
Item {
    id: root

    required property var backend
    property bool controlsActive: true
    property bool inInterlude: false

    signal closeRequested()
    signal wakeRequested()

    // ---- simulated screen size --------------------------------------------------
    // Whatever the real resolution, one simulated pixel covers several real ones.
    readonly property real dpr: Screen.devicePixelRatio
    readonly property real aspect: height > 0 ? width / height : 16 / 9
    readonly property int vh: Math.round(Math.max(320, 545 / aspect))
    readonly property int vw: Math.round(vh * aspect)

    readonly property real bulge: 0.07

    // ---- document ---------------------------------------------------------------
    property var doc: Word.buildDocument([], { title: "", byline: "" }, measure)
    property int stepIndex: 0
    property double shownPos: 0
    readonly property var step: doc.steps[Math.min(stepIndex, doc.steps.length - 1)]
    readonly property var row: doc.rows[step.row]
    readonly property var rowState: Word.rowView(doc, step.row, step, measure)

    FontMetrics {
        id: bodyMetrics
        font.pixelSize: 23
    }
    FontMetrics {
        id: titleMetrics
        font.pixelSize: 31
        font.weight: Font.Bold
    }
    function measure(text, font) { // scripts the bitmap font lacks
        return (font === "title" ? titleMetrics : bodyMetrics).advanceWidth(text);
    }

    function rebuild() {
        doc = Word.buildDocument(backend.lines, {
            title: backend.title,
            byline: backend.artist !== "" ? i18nc("by <artist>", "by %1", backend.artistsDisplay || backend.artist) : ""
        }, measure);
        stepIndex = 0;
        follow(true);
    }

    function follow(force) {
        const pos = backend.displayPosNs;
        // The clock is corrected against the player and can step back a few ms,
        // which would take back a letter for one frame.
        if (!force && backend.isPlaying && pos < shownPos && shownPos - pos < 250000000) {
            return;
        }
        shownPos = pos;
        const i = Word.stepAt(doc, pos, stepIndex);
        if (i !== stepIndex) {
            stepIndex = i;
            caretHold = 16;
            caretOn = true;
        }
    }

    Connections {
        target: root.backend
        function onDisplayPosNsChanged() { root.follow(false); }
        function onLinesChanged() { Qt.callLater(root.rebuild); }
        function onTitleChanged() { Qt.callLater(root.rebuild); }
        function onArtistChanged() { Qt.callLater(root.rebuild); }
    }
    Component.onCompleted: rebuild()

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

    // ---- slow clock: cursor blinking, tube noise, taskbar clock --------------------
    property bool caretOn: true
    property int caretHold: 0 // ticks the cursor stays lit after a key
    property int tick: 0
    property string clock: ""
    Timer {
        interval: 33
        repeat: true
        running: root.visible
        triggeredOnStart: true
        onTriggered: {
            root.tick = (root.tick + 1) % 360000;
            if (root.caretHold > 0) {
                root.caretHold--;
            } else if (root.tick % 16 === 0) {
                root.caretOn = !root.caretOn;
            }
            if (root.tick % 30 === 1) {
                root.clock = new Date().toLocaleTimeString(Qt.locale("en_US"), "h:mm AP");
            }
        }
    }

    property real power
    NumberAnimation on power {
        from: 0
        to: 1
        duration: 1300
        easing.type: Easing.InOutSine
    }

    // ---- camera ---------------------------------------------------------------------
    readonly property real time: tick / 30
    // Held by hand, but by a careful one: slow drift of a few pixels.
    // x, y: offset, z: roll, w: distance (the frame of the monitor is just in view)
    readonly property vector4d shot: Qt.vector4d(
        .0022 * Math.sin(time * .61) + .0014 * Math.sin(time * 1.37 + 1) + .0005 * Math.sin(time * 3.1),
        .0030 * Math.sin(time * .47 + 2) + .0018 * Math.sin(time * 1.13) + .0007 * Math.sin(time * 2.7 + 1),
        .0011 * Math.sin(time * .38 + .5) + .0005 * Math.sin(time * .97),
        1.055 + .0035 * Math.sin(time * .21))

    // The autofocus needs a moment to find the screen
    property real blurred
    SequentialAnimation on blurred {
        PropertyAction { value: 1 }
        PauseAnimation { duration: 700 }
        NumberAnimation { to: .12; duration: 650; easing.type: Easing.InOutQuad }
        NumberAnimation { to: .3; duration: 260; easing.type: Easing.InOutSine }
        NumberAnimation { to: 0; duration: 420; easing.type: Easing.OutQuad }
    }

    // ---- mouse --------------------------------------------------------------------
    // Where a point of the window lies on the simulated screen (aim() and warp() in crt.frag).
    function toDesk(x, y) {
        const a = height / width;
        const sx = x / width * 2 - 1, sy = (y / height * 2 - 1) * a;
        const c = Math.cos(shot.z), s = Math.sin(shot.z);
        const px = (c * sx - s * sy) * shot.w + shot.x, py = (s * sx + c * sy) * shot.w / a + shot.y;
        const k = 1 + bulge * (px * px + py * py * a * a);
        return Qt.point((px * k / (1 + bulge) * .5 + .5) * vw,
                        (py * k / (1 + bulge * a * a) * .5 + .5) * vh);
    }

    property string hovered: ""
    function targetAt(p) {
        const inside = (item, pad) => {
            const q = item.mapFromItem(desk, p.x, p.y);
            return q.x >= -pad && q.y >= -pad && q.x < item.width + pad && q.y < item.height + pad;
        };
        if (inside(closeButton, 1)) return "close";
        if (inside(songBar, 1)) return "seek";
        for (let i = 0; i < tools.count; i++) {
            const tool = tools.itemAt(i);
            if (tool && tool.action !== "" && inside(tool, 1)) return tool.action;
        }
        return "";
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.hovered !== "" ? Qt.PointingHandCursor : root.controlsActive ? Qt.ArrowCursor : Qt.BlankCursor
        onPositionChanged: mouse => root.hovered = root.targetAt(root.toDesk(mouse.x, mouse.y))
        onExited: root.hovered = ""
        onClicked: mouse => {
            root.wakeRequested();
            const p = root.toDesk(mouse.x, mouse.y);
            switch (root.targetAt(p)) {
            case "close":
                root.closeRequested();
                break;
            case "previous":
                root.backend.previousTrack();
                break;
            case "play":
                root.backend.playPause();
                break;
            case "next":
                root.backend.nextTrack();
                break;
            case "seek":
                if (root.backend.lengthNs > 0) {
                    const x = songBar.mapFromItem(desk, p.x, p.y).x;
                    root.backend.seekToSeconds(Math.max(0, Math.min(1, x / songBar.width)) * root.backend.lengthNs / 1e9);
                }
                break;
            }
        }
    }

    // ---- building blocks ---------------------------------------------------------------
    component PixelText: Item {
        id: label
        property string text: ""
        property string font: "ui"
        property color color: "#000000"
        readonly property bool bitmap: Word.canDraw(text, font)

        width: bitmap ? Word.textWidth(text, font) : Math.ceil(fallback.implicitWidth)
        height: Word.fontHeight(font)

        Shape {
            visible: label.bitmap
            ShapePath {
                strokeWidth: -1
                fillColor: label.color
                PathSvg { path: label.bitmap ? Word.textPath(label.text, label.font) : "" }
            }
        }
        Text { // other scripts
            id: fallback
            visible: !label.bitmap
            text: label.bitmap ? "" : label.text
            textFormat: Text.PlainText
            color: label.color
            y: Word.ascent(label.font) - baselineOffset
            font.pixelSize: label.font === "title" ? 31 : label.font === "body" ? 23 : 11
            font.weight: label.font === "title" || label.font === "uiBold" ? Font.Bold : Font.Normal
            renderType: Text.QtRendering
        }
    }

    component Wave: Shape {
        id: wave
        property int length: 0
        property color color: "#ff0000"
        ShapePath {
            strokeWidth: -1
            fillColor: wave.color
            PathSvg { path: Word.wavePath(wave.length, wave.x & 3) }
        }
    }

    component ToolIcon: Image {
        property int number: 0
        source: "word-icons.png"
        sourceClipRect: Qt.rect(number * 16, 0, 16, 16)
        width: 16
        height: 16
        smooth: false
    }

    component VGradient: Rectangle {
        property color from
        property color to
        gradient: Gradient {
            GradientStop { position: 0; color: from }
            GradientStop { position: 1; color: to }
        }
    }

    // Four dots at the left end of a toolbar
    component Grip: Column {
        spacing: 2
        Repeater {
            model: 4
            Rectangle { width: 2; height: 2; color: "#5c7fb8" }
        }
    }

    component Separator: Rectangle {
        width: 1
        color: "#6a8ccb"
        Rectangle { x: 1; width: 1; height: parent.height; color: "#f1f7ff" }
    }

    component ScrollButton: VGradient {
        id: scrollButton
        property int turn: 0 // 0 up, 1 right, 2 down, 3 left
        width: 13
        height: 13
        from: "#e4edfe"
        to: "#b4c9f7"
        border.width: 1
        border.color: "#8fa9dd"
        Repeater {
            model: 3
            Rectangle {
                required property int index
                readonly property int across: 1 + index * 2
                readonly property bool vertical: scrollButton.turn % 2 === 0
                readonly property int along: scrollButton.turn === 0 || scrollButton.turn === 3 ? 5 + index : 7 - index
                color: "#3b5da8"
                width: vertical ? across : 1
                height: vertical ? 1 : across
                x: vertical ? 6 - index : along
                y: vertical ? along : 6 - index
            }
        }
    }

    component WindowButton: VGradient {
        property string kind: "close"
        width: 15
        height: 14
        radius: 2
        border.width: 1
        border.color: "#ffffff"
        from: kind === "close" ? (root.hovered === "close" ? "#ffa080" : "#ee8566") : "#5a93f7"
        to: kind === "close" ? "#c9370e" : "#1c50d0"
        Rectangle { visible: parent.kind === "minimize"; x: 4; y: 9; width: 5; height: 2; color: "#ffffff" }
        Rectangle { visible: parent.kind === "restore"; x: 4; y: 4; width: 7; height: 6; color: "transparent"; border.width: 1; border.color: "#ffffff" }
        Repeater {
            model: parent.kind === "close" ? 12 : 0
            Rectangle {
                required property int index
                readonly property int n: index % 6
                width: 2
                height: 1
                color: "#ffffff"
                x: 4 + (index < 6 ? n : 5 - n)
                y: 4 + n
            }
        }
    }

    // ---- the simulated screen --------------------------------------------------------------
    Item {
        id: desk
        width: root.vw
        height: root.vh
        clip: true

        readonly property int viewTop: 69           // below title, menu, toolbar and ruler
        readonly property int viewBottom: height - 46 // above scroll bar, status bar and taskbar
        readonly property int middle: Math.round((viewTop + viewBottom) / 2)

        Rectangle {
            anchors.fill: parent
            color: "#8d97ac"
        }

        // ---- pages ----
        Item {
            id: paper

            // Trails the cursor smoothly: the target moves with every key
            property real cameraX: Word.MARGIN_X + Word.cameraAt(root.row, root.rowState.caret, desk.width / 2)
            Behavior on cameraX { SmoothedAnimation { duration: 480; velocity: -1 } }
            property real camera: root.row.y + root.row.h / 2
            Behavior on camera {
                NumberAnimation {
                    duration: root.step.row > 0 && root.doc.rows[root.step.row - 1].page !== root.row.page ? 620 : 190
                    easing.type: Easing.InOutQuad
                }
            }
            x: Math.round(desk.width / 2) - Math.round(cameraX)
            y: desk.middle - Math.round(camera)

            Repeater {
                model: 3 // the page, the one before and the one after
                Item {
                    id: sheet
                    required property int index
                    readonly property int page: root.row.page - 1 + index
                    visible: page >= 0 && page < root.doc.pages
                    y: page * (Word.PAGE_H + Word.PAGE_GAP)

                    Rectangle { x: 3; y: 3; width: Word.PAGE_W; height: Word.PAGE_H; color: "#4a5163" }
                    Rectangle {
                        width: Word.PAGE_W
                        height: Word.PAGE_H
                        color: "#ffffff"
                        border.width: 1
                        border.color: "#000000"
                    }
                    PixelText {
                        x: Math.round((Word.PAGE_W - width) / 2)
                        y: Word.PAGE_H - 24
                        text: String(sheet.page + 1)
                        color: "#555555"
                    }
                }
            }

            Repeater {
                model: 8 // rows in view; each delegate keeps its row while the text moves up
                Item {
                    id: line
                    required property int index
                    readonly property int number: {
                        const back = (root.step.row - index) % 8;
                        return root.step.row - (back < 0 ? back + 8 : back);
                    }
                    readonly property var source: number >= 0 ? root.doc.rows[number] : null
                    readonly property var view: !source ? ({ words: [], marks: [] })
                        : number === root.step.row ? root.rowState
                        : Word.rowView(root.doc, number, root.step, root.measure)

                    visible: source !== null
                    x: Word.MARGIN_X
                    y: source ? source.y : 0

                    Repeater {
                        model: line.view.words.length
                        PixelText {
                            required property int index
                            readonly property var word: line.view.words[index] || ({ text: "", x: 0 })
                            x: word.x
                            text: word.text
                            font: line.source ? line.source.font : "body"
                        }
                    }
                    Repeater {
                        model: line.view.marks.length
                        Wave {
                            required property int index
                            readonly property var mark: line.view.marks[index] || ({ x: 0, w: 0, red: true })
                            x: mark.x
                            y: Word.ascent(line.source ? line.source.font : "body") + 3
                            length: mark.w
                            color: mark.red ? "#ff0000" : "#008a1c"
                        }
                    }
                }
            }

            // The cursor
            Rectangle {
                visible: root.caretOn && !root.showStatus
                x: Word.MARGIN_X + root.rowState.caret + 1
                y: root.row.y + 2
                width: 2
                height: Word.fontHeight(root.row.font) - 2
                color: "#000000"
            }

            // What the proofreader has to say
            Rectangle {
                id: tip
                readonly property var at: root.rowState.words[root.step.tipWord]
                visible: root.step.tip !== "" && at !== undefined
                width: tipText.width + 8
                height: 17
                // under the word, but inside the window
                x: at ? Math.max(18 - paper.x, Math.min(desk.width - 18 - width - paper.x,
                    Word.MARGIN_X + Math.round(at.x + at.width / 2 - width / 2))) : 0
                y: root.row.y + root.row.h + 4
                color: "#ffffe1"
                border.width: 1
                border.color: "#000000"
                PixelText {
                    id: tipText
                    x: 4
                    y: 2
                    text: root.step.tip
                    color: root.step.tipRed ? "#c00000" : "#006a16"
                }
            }
        }

        // ---- rulers ----
        Rectangle {
            y: 57
            width: parent.width
            height: 12
            color: "#9ebef5"
            Rectangle { x: paper.x; y: 2; width: Word.PAGE_W; height: 8; color: "#6f93d6" }
            Rectangle { x: paper.x + Word.MARGIN_X; y: 2; width: Word.TEXT_W; height: 8; color: "#ffffff" }
            Repeater {
                model: Math.floor(Word.TEXT_W / 8)
                Item {
                    required property int index
                    x: paper.x + Word.MARGIN_X + index * 8
                    Rectangle { visible: index % 8 !== 0; x: 0; y: index % 4 === 0 ? 4 : 5; width: 1; height: index % 4 === 0 ? 4 : 2; color: "#333333" }
                    PixelText { visible: index > 0 && index % 8 === 0; x: -3; y: 0; text: String(index / 8) }
                }
            }
            Rectangle { x: paper.x + Word.MARGIN_X - 3; y: 1; width: 7; height: 3; color: "#c9daf6"; border.width: 1; border.color: "#33415c" }
            Rectangle { x: paper.x + Word.MARGIN_X - 3; y: 8; width: 7; height: 3; color: "#c9daf6"; border.width: 1; border.color: "#33415c" }
            Rectangle { x: paper.x + Word.MARGIN_X + Word.TEXT_W - 3; y: 8; width: 7; height: 3; color: "#c9daf6"; border.width: 1; border.color: "#33415c" }
        }
        Rectangle {
            id: sideRuler
            y: desk.viewTop
            width: 13
            height: desk.viewBottom - desk.viewTop
            color: "#9ebef5"
            clip: true
            Repeater {
                model: 3
                Item {
                    required property int index
                    readonly property int page: root.row.page - 1 + index
                    visible: page >= 0
                    y: paper.y - sideRuler.y + page * (Word.PAGE_H + Word.PAGE_GAP)
                    Rectangle { x: 2; width: 9; height: Word.PAGE_H; color: "#6f93d6" }
                    Rectangle { x: 2; y: Word.MARGIN_Y; width: 9; height: Word.PAGE_H - 2 * Word.MARGIN_Y; color: "#ffffff" }
                    Repeater {
                        model: Word.ROWS_PER_PAGE
                        Item {
                            required property int index
                            y: Word.MARGIN_Y + index * Word.ROW_H
                            Rectangle { x: 5; y: 8; width: 3; height: 1; color: "#333333" }
                            Rectangle { x: 4; y: 16; width: 5; height: 1; color: "#333333" }
                            Rectangle { x: 5; y: 24; width: 3; height: 1; color: "#333333" }
                            PixelText { visible: index > 0; x: 3; y: -6; text: String(index) }
                        }
                    }
                }
            }
        }

        // ---- vertical scroll bar: how far into the document ----
        Rectangle {
            id: pageBar
            x: parent.width - width
            y: desk.viewTop
            width: 13
            height: desk.viewBottom - desk.viewTop
            color: "#eef3fe"
            ScrollButton { turn: 0 }
            ScrollButton { turn: 2; y: parent.height - height }
            VGradient {
                readonly property real total: root.doc.pages * (Word.PAGE_H + Word.PAGE_GAP)
                from: "#c9d9fd"
                to: "#b0c6f6"
                border.width: 1
                border.color: "#8fa9dd"
                width: 13
                height: Math.max(16, Math.round((parent.height - 28) / Math.max(1.5, root.doc.pages)))
                y: 14 + Math.round((parent.height - 28 - height) * Math.max(0, Math.min(1, paper.camera / total)))
            }
        }

        // ---- title bar ----
        Rectangle {
            width: parent.width
            height: 19
            gradient: Gradient {
                GradientStop { position: 0; color: "#4a9bff" }
                GradientStop { position: .16; color: "#0a62ee" }
                GradientStop { position: .75; color: "#0054e0" }
                GradientStop { position: 1; color: "#003cb8" }
            }
            ToolIcon { x: 3; y: 1; number: 33 }
            PixelText {
                id: windowTitle
                readonly property string caption: Word.fit(root.backend.title !== "" ? root.backend.title : i18n("Document1"), "uiBold", desk.width - 170)
                    + " - Spicy Word"
                x: 24
                y: 4
                font: "uiBold"
                text: caption
                color: "#00236e"
            }
            PixelText { x: 23; y: 3; font: "uiBold"; text: windowTitle.caption; color: "#ffffff" }
            WindowButton { kind: "minimize"; x: parent.width - 50; y: 2 }
            WindowButton { kind: "restore"; x: parent.width - 34; y: 2 }
            WindowButton { id: closeButton; kind: "close"; x: parent.width - 18; y: 2 }
        }

        // ---- menu bar ----
        Rectangle {
            y: 19
            width: parent.width
            height: 17
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: "#9ebef5" }
                GradientStop { position: 1; color: "#c4dafa" }
            }
            Grip { x: 3; y: 1 }
            Row {
                x: 11
                y: 2
                spacing: 11
                Repeater {
                    // name, underlined letter
                    model: [["File", 0], ["Edit", 0], ["View", 0], ["Insert", 0], ["Format", 1], ["Tools", 0], ["Table", 1], ["Window", 0], ["Help", 0]]
                    PixelText {
                        required property var modelData
                        text: modelData[0]
                        Rectangle {
                            x: Word.textWidth(modelData[0].slice(0, modelData[1]), "ui")
                            y: 12
                            width: Word.textWidth(modelData[0][modelData[1]], "ui") - 1
                            height: 1
                            color: "#000000"
                        }
                    }
                }
            }
            Rectangle {
                x: parent.width - width - 6
                y: 1
                width: 138
                height: 15
                visible: parent.width > 500
                color: "#ffffff"
                border.width: 1
                border.color: "#7f9db9"
                PixelText { x: 4; y: 1; text: "Type a question for help"; color: "#808080" }
            }
        }

        // ---- toolbar ----
        Rectangle {
            y: 36
            width: parent.width
            height: 21
            color: "#9ebef5"
            VGradient {
                width: parent.width - 3
                height: 20
                radius: 3
                from: "#e3efff"
                to: "#89aee5"
                Rectangle { anchors.bottom: parent.bottom; x: 2; width: parent.width - 4; height: 1; color: "#3b619c" }
            }
            Grip { x: 3; y: 3 }
            Row {
                x: 10
                y: 1
                Repeater {
                    id: tools
                    // [icon number, action, pressed], "|" or a [text, width] drop-down list
                    model: {
                        const bold = root.row.kind === "title";
                        return [[0], [1], [2], [3], [5], "|", [6], [7], [8], "|", [10], [11], "|",
                            [16, "previous"], [root.backend.isPlaying ? 18 : 17, "play"], [19, "next"], "|",
                            ["Times New Roman", 102], [bold ? "24" : "16", 29], "|",
                            [20, "", bold], [21], [22], "|", [23, "", true], [24], [25], "|", [28], [31], [32]];
                    }
                    Item {
                        id: tool
                        required property var modelData
                        readonly property bool separator: modelData === "|"
                        readonly property bool list: !separator && typeof modelData[0] === "string"
                        readonly property string action: separator || list ? "" : (modelData[1] || "")
                        readonly property bool pressed: !separator && !list && modelData[2] === true
                        readonly property bool hot: action !== "" && root.hovered === action

                        width: separator ? 5 : list ? modelData[1] + 2 : 17
                        height: 18

                        Separator { visible: tool.separator; x: 1; y: 2; height: 14 }
                        Rectangle {
                            visible: tool.hot || tool.pressed
                            width: 18
                            height: 18
                            color: tool.hot ? "#ffd58c" : "#ffc16a"
                            border.width: 1
                            border.color: "#000080"
                        }
                        ToolIcon {
                            visible: !tool.separator && !tool.list
                            x: 1
                            y: 1
                            number: visible ? tool.modelData[0] : 0
                        }
                        Rectangle {
                            visible: tool.list
                            y: 2
                            width: parent.width - 2
                            height: 15
                            color: "#ffffff"
                            border.width: 1
                            border.color: "#7f9db9"
                            PixelText { x: 3; y: 1; text: tool.list ? tool.modelData[0] : "" }
                            Rectangle { x: parent.width - 8; y: 6; width: 5; height: 1; color: "#000000" }
                            Rectangle { x: parent.width - 7; y: 7; width: 3; height: 1; color: "#000000" }
                            Rectangle { x: parent.width - 6; y: 8; width: 1; height: 1; color: "#000000" }
                        }
                    }
                }
            }
        }

        // ---- view buttons and horizontal scroll bar: where the song is ----
        Rectangle {
            y: desk.viewBottom
            width: parent.width
            height: 13
            color: "#c4dafa"
            Rectangle { x: 28; width: 13; height: 13; color: "#ffc16a"; border.width: 1; border.color: "#000080" }
            Repeater {
                model: 4
                Item {
                    required property int index
                    x: 3 + index * 13
                    y: 3
                    Repeater {
                        model: 4
                        Rectangle { required property int index; y: index * 2; width: index % 2 ? 5 : 7; height: 1; color: "#173d8f" }
                    }
                }
            }
            Rectangle {
                id: songBar
                x: 58
                width: parent.width - 58 - 13
                height: 13
                color: "#eef3fe"
                ScrollButton { turn: 3 }
                ScrollButton { turn: 1; x: parent.width - width }
                VGradient {
                    readonly property real done: root.backend.lengthNs > 0
                        ? Math.max(0, Math.min(1, root.backend.audioPosNs / root.backend.lengthNs)) : 0
                    x: 14 + Math.round((parent.width - 28 - width) * done)
                    width: 46
                    height: 13
                    from: root.hovered === "seek" ? "#e2ebff" : "#c9d9fd"
                    to: "#aac1f5"
                    border.width: 1
                    border.color: "#8fa9dd"
                    Repeater {
                        model: 4
                        Rectangle { required property int index; x: 19 + index * 2; y: 4; width: 1; height: 5; color: "#7f9bd6" }
                    }
                }
            }
        }

        // ---- status bar ----
        Rectangle {
            id: statusBar
            y: desk.viewBottom + 13
            width: parent.width
            height: 14
            color: "#b9d0f5"
            Rectangle { width: parent.width; height: 1; color: "#eaf2ff" }
            Repeater {
                model: [
                    [6, i18n("Page %1", root.row.page + 1)],
                    [54, "Sec 1"],
                    [92, (root.row.page + 1) + "/" + root.doc.pages],
                    [128, "At " + ((Word.MARGIN_Y + (root.row.line - 1) * Word.ROW_H) / 72).toFixed(1) + "\""],
                    [170, "Ln " + root.row.line],
                    [206, "Col " + (root.rowState.column + 1)],
                    [252, "REC", true], [280, "TRK", true], [308, "EXT", true], [336, "OVR", !root.step.wrong],
                    [368, root.doc.foreign ? i18n("No proofing") : "English (U.S.)"],
                    [452, root.backend.hasTrack ? root.backend.formatTimeNs(root.backend.audioPosNs) + " / " + root.backend.formatTimeNs(root.backend.lengthNs) : ""]
                ]
                PixelText {
                    required property var modelData
                    x: modelData[0]
                    y: 1
                    text: modelData[1]
                    color: modelData[2] ? "#8299c2" : "#000000"
                }
            }
            Repeater {
                model: [122, 246, 274, 302, 330, 362, 446, 530]
                Rectangle { required property int modelData; x: modelData; y: 2; width: 1; height: 10; color: "#86a3d6" }
            }
        }

        // ---- taskbar ----
        Rectangle {
            y: desk.viewBottom + 27
            width: parent.width
            height: 19
            gradient: Gradient {
                GradientStop { position: 0; color: "#5b94f2" }
                GradientStop { position: .2; color: "#2a66e0" }
                GradientStop { position: 1; color: "#1c48b8" }
            }
            VGradient {
                width: 52
                height: 19
                from: "#5fbf57"
                to: "#2b7f27"
                Rectangle { x: 52; width: 1; height: 19; color: "#123a8c" }
                ToolIcon { x: 4; y: 2; number: 17 }
                PixelText { x: 22; y: 4; font: "uiBold"; text: "start"; color: "#1c4f1a" }
                PixelText { x: 21; y: 3; font: "uiBold"; text: "start"; color: "#ffffff" }
            }
            Rectangle {
                x: 60
                y: 2
                width: 150
                height: 16
                color: "#1b45a8"
                border.width: 1
                border.color: "#12327e"
                ToolIcon { x: 3; y: 0; number: 33 }
                PixelText { x: 22; y: 2; color: "#ffffff"; text: Word.fit(windowTitle.caption, "ui", 122) }
            }
            VGradient {
                x: parent.width - width
                width: 62
                height: 19
                from: "#3aa6f4"
                to: "#1280d6"
                Rectangle { width: 1; height: 19; color: "#0b4c9c" }
                PixelText { x: Math.round((62 - width) / 2); y: 3; text: root.clock; color: "#ffffff" }
            }
        }

        // ---- message box: no track, fetching, no lyrics ----
        Rectangle {
            visible: root.showStatus
            width: Math.max(200, message.width + 70)
            height: 84
            x: Math.round((parent.width - width) / 2)
            y: Math.round((parent.height - height) / 2)
            color: "#ece9d8"
            border.width: 2
            border.color: "#0a49c6"
            VGradient {
                width: parent.width
                height: 18
                from: "#3b86f7"
                to: "#0048cf"
                PixelText { x: 6; y: 3; font: "uiBold"; text: "Spicy Word"; color: "#ffffff" }
                WindowButton { x: parent.width - 18; y: 2 }
            }
            ToolIcon { x: 16; y: 29; number: 34 }
            PixelText { id: message; x: 44; y: 31; text: root.statusText }
            Rectangle {
                x: Math.round((parent.width - width) / 2)
                y: 56
                width: 60
                height: 18
                radius: 2
                color: "#f6f5ef"
                border.width: 1
                border.color: "#003c74"
                PixelText { x: Math.round((60 - width) / 2); y: 3; text: "OK" }
            }
        }
    }

    ShaderEffectSource {
        id: capture
        sourceItem: desk
        hideSource: true
        textureSize: Qt.size(root.vw, root.vh)
        smooth: true
        visible: false
    }

    // The light the picture throws around, in two sizes. Each blur is two passes in a
    // tiny texture; they only run when the picture changes.
    component Blur: ShaderEffect {
        id: blur
        property var source
        property real margin: 1
        property size stride
        readonly property alias result: output
        fragmentShader: "shaders/glow.frag.qsb"
        blending: false
        ShaderEffectSource {
            id: output
            parent: root
            sourceItem: blur
            hideSource: true
            visible: false
            format: ShaderEffectSource.RGBA16F
            textureSize: Qt.size(blur.width, blur.height)
        }
    }
    readonly property real spill: 1.3 // glow textures reach this far beyond the picture

    Blur { id: glowX; width: 256; height: 144; source: capture; margin: root.spill; stride: Qt.size(root.spill / 256, 0) }
    Blur { id: glowY; width: 256; height: 144; source: glowX.result; stride: Qt.size(0, 1 / 144) }
    Blur { id: hazeX; width: 64; height: 36; source: glowY.result; stride: Qt.size(1 / 64, 0) }
    Blur { id: hazeY; width: 64; height: 36; source: hazeX.result; stride: Qt.size(0, 1 / 36) }

    ShaderEffect {
        anchors.fill: parent
        property var source: capture
        property var glow: glowY.result
        property var haze: hazeY.result
        property real bulge: root.bulge
        property real time: root.time
        property real power: root.power
        property real blurred: root.blurred
        property real margin: root.spill
        property size res: Qt.size(width * root.dpr, height * root.dpr)
        property size grid: Qt.size(root.vw, root.vh)
        property vector4d shot: root.shot
        fragmentShader: "shaders/crt.frag.qsb"
    }
}
