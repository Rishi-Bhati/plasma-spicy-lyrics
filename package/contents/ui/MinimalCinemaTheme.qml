import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import org.kde.kirigami as Kirigami

// "Brat" full-screen theme: inspired by the brat album cover — flat lime
// green background, one lowercase black word in the center (Calibri, slightly
// blurred so it looks soft, punctuation stripped). No album art, no
// title/artist, no seek bar. The only controls are Previous / Next directly
// below the word; they only appear while the mouse is moving (the shell fades
// `controlsActive`). Esc still exits (handled by the shell), as do the usual
// keyboard shortcuts.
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

    // ---- current word (or short-word bundle) --------------------------------
    // Tokens are real word timings when word-sync is available, or estimated
    // from the line window otherwise (LyricBackend).
    readonly property var activeLine: (backend.activeLineIndex >= 0 && backend.activeLineIndex < backend.lines.length)
        ? backend.lines[backend.activeLineIndex] : null

    // Brat look: all lowercase, no punctuation (e.g. "Don't," -> "dont").
    // Punctuation-only tokens (e.g. "—") become empty.
    function cleanWord(word) {
        return String(word || "").toLowerCase()
            .replace(/[!\"#$%&'()*+,\-.\/:;<=>?@\[\\\]^_`{|}~¡¿«»‹›“”„‘’‚–—…·•‧，。！？、；：（）【】《》〈〉「」『』〔〕]/g, "")
            .trim();
    }

    // Words shown for less than this are bundled with the following word(s)
    // until the bundle as a whole is on screen for at least this long.
    readonly property double minShowNs: 200000000

    // The active line split into display groups:
    //   [{ startNs, text, parts: [{ text, bg, spaceBefore }] }]
    // `bg` marks words inside parentheses (backing vocals / ad-libs), which
    // render smaller. `text` is the plain joined text (used for sizing).
    // A word "shows" from its start until the next word starts (the last word
    // until the end of the line). Rebuilt only when the line changes.
    readonly property var wordGroups: {
        const line = activeLine;
        if (!line || !line.tokens || line.tokens.length === 0) {
            return [];
        }
        const toks = line.tokens;
        const lineEnd = Number(line.endNs || 0);
        const groups = [];
        let cur = null;
        let inParen = false;
        for (let i = 0; i < toks.length; i++) {
            // Parenthesis state is tracked on the raw text, before cleanWord
            // strips the brackets. A token is "bg" if it starts inside or opens
            // a parenthesis, e.g. "(Bou-bou-", "love)", "(Ah)".
            const raw = String(toks[i].text || "").trim();
            const bg = inParen || raw.startsWith("(");
            for (const ch of raw) {
                if (ch === "(") inParen = true;
                else if (ch === ")") inParen = false;
            }
            const start = Number(toks[i].startNs || 0);
            const end = (i + 1 < toks.length)
                ? Number(toks[i + 1].startNs || 0)
                : Math.max(lineEnd, Number(toks[i].endNs || 0));
            const word = cleanWord(toks[i].text);
            if (!cur) {
                cur = { startNs: start, text: "", parts: [], spaceBefore: false };
            }
            if (word !== "") {
                const space = cur.text !== "" && cur.spaceBefore;
                cur.text += (space ? " " : "") + word;
                cur.parts.push({ text: word, bg: bg, spaceBefore: space });
                cur.spaceBefore = toks[i].hasSpaceAfter !== false;
            }
            // Close the group once it lasts long enough (or the line ends).
            if (end - cur.startNs >= minShowNs || i + 1 === toks.length) {
                if (cur.text !== "") {
                    groups.push({ startNs: cur.startNs, text: cur.text, parts: cur.parts });
                }
                cur = null;
            }
        }
        return groups;
    }

    // Last group whose start has been reached.
    readonly property int activeGroupIndex: {
        let idx = -1;
        for (let i = 0; i < wordGroups.length; i++) {
            if (wordGroups[i].startNs <= backend.displayPosNs) {
                idx = i;
            } else {
                break;
            }
        }
        return idx;
    }

    readonly property var liveGroup: activeGroupIndex >= 0 ? wordGroups[activeGroupIndex] : null

    // The word on screen holds until the next one arrives — through the gaps
    // between lines and through instrumental parts — so only words ever show
    // (no interlude dots, no blank flashes).
    property var heldGroup: null

    // Emphasis for repeats: each time the same word comes straight back
    // ("yeah yeah yeah"), it is drawn a step bigger; any different word
    // resets it. Instant, no animation.
    property int repeatCount: 0
    readonly property int maxRepeatSteps: 4
    readonly property real repeatStep: 0.18
    readonly property real emphasis: 1 + repeatStep * Math.min(repeatCount, maxRepeatSteps)

    onLiveGroupChanged: {
        const g = liveGroup;
        if (!g) {
            return;
        }
        const h = heldGroup;
        // Same group re-evaluated (e.g. lines re-emitted): not a new word.
        if (h && h.startNs === g.startNs && h.text === g.text) {
            heldGroup = g;
            return;
        }
        repeatCount = (h && h.text === g.text) ? repeatCount + 1 : 0;
        heldGroup = g;
    }
    Connections {
        target: root.backend
        function onLinesChanged() {
            root.repeatCount = 0;
            root.heldGroup = root.liveGroup;
        }
    }

    readonly property string displayWord: heldGroup ? heldGroup.text : ""

    // Parenthesised words render at this fraction of the main word size.
    readonly property real bgScale: 0.6

    // Rich text for the held group: main words at full size, parenthesised
    // ones smaller. cleanWord() already strips <, >, &, quotes, so the words
    // are safe to embed as-is.
    // A group that is entirely parenthesised is simply drawn at the small
    // size (so it stays vertically centered); only mixed groups use spans.
    readonly property bool allBg: !!heldGroup && heldGroup.parts.length > 0
        && heldGroup.parts.every(p => p.bg)
    readonly property int bgPixelSize: Math.max(14, Math.round(wordPixelSize * bgScale))
    readonly property string displayHtml: {
        if (!heldGroup) {
            return "";
        }
        if (allBg) {
            return heldGroup.text;
        }
        let html = "";
        for (const part of heldGroup.parts) {
            const sp = part.spaceBefore ? " " : "";
            html += part.bg
                ? '<span style="font-size:' + bgPixelSize + 'px">' + sp + part.text + '</span>'
                : sp + part.text;
        }
        return html;
    }
    readonly property bool showStatus: backend.lines.length === 0

    // ---- word sizing --------------------------------------------------------
    // Deliberately small, like the cover text relative to the canvas.
    readonly property int baseWordSize: Math.max(36, Math.min(110, Math.round(Math.min(Math.max(width, 1), Math.max(height, 1)) * 0.10)))

    FontMetrics {
        id: wordMetrics
        font.family: "Calibri"
        font.pixelSize: root.baseWordSize
        font.weight: Font.Normal
    }

    // Shrink very long words so they always fit on one line.
    // Repeat emphasis scales it up, still capped so it fits.
    readonly property int wordPixelSize: {
        const target = Math.round(baseWordSize * emphasis);
        if (displayWord === "") {
            return target;
        }
        const advance = wordMetrics.advanceWidth(displayWord) * emphasis;
        const maxWidth = Math.max(200, width * 0.8);
        if (advance <= 0 || advance <= maxWidth) {
            return target;
        }
        return Math.max(28, Math.floor(target * maxWidth / advance));
    }

    // Flat brat-green backdrop (sampled from the cover art)
    Rectangle {
        anchors.fill: parent
        color: "#8ace00"
    }

    // The word / status sit dead center; Previous/Next sit near the bottom.
    readonly property int wordPad: 24
    readonly property real wordStretchY: 1.18
    readonly property int stageHeight: Math.round(baseWordSize * 1.4) + wordPad * 2

    Item {
        id: stage
        anchors.centerIn: parent
        width: root.width
        height: root.stageHeight

        // The current word, dead center. The container is sized to the
        // text plus a fixed margin, and the soft blur is a layer effect on
        // it with auto-padding OFF: with auto-padding on, a layer effect
        // draws the item-sized texture into a larger padded rect, which
        // stretched and cropped the glyphs. The margin (> blurMax) keeps
        // descenders and the blur halo inside the texture.
        Item {
            id: wordBox
            anchors.centerIn: parent
            width: Math.ceil(wordText.implicitWidth) + root.wordPad * 2
            height: Math.ceil(wordText.implicitHeight * root.wordStretchY) + root.wordPad * 2
            visible: root.displayWord !== ""
            layer.enabled: visible
            layer.smooth: true
            layer.effect: MultiEffect {
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 0.5
                blurMax: 8
            }
            Text {
                id: wordText
                anchors.centerIn: parent
                text: root.displayHtml
                textFormat: Text.RichText
                wrapMode: Text.NoWrap
                renderType: Text.QtRendering
                color: "#000000"
                font.family: "Calibri"
                font.pixelSize: root.allBg ? root.bgPixelSize : root.wordPixelSize
                font.weight: Font.Normal
                // Slight vertical stretch for the condensed brat look
                transform: Scale {
                    origin.x: wordText.width / 2
                    origin.y: wordText.height / 2
                    yScale: root.wordStretchY
                }
            }
        }

        // No lyrics yet: one muted line instead of an unexplained blank screen
        Text {
            anchors.centerIn: parent
            visible: root.showStatus
            width: Math.min(520, root.width * 0.8)
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            color: Qt.rgba(0, 0, 0, 0.62)
            font.family: "Calibri"
            font.pixelSize: 20
            text: {
                if (!root.backend.hasTrack) {
                    return root.backend.spotifyAuthNeeded
                        ? i18n("Spotify Direct enabled — click Authorize Spotify in Widget Settings")
                        : i18n("Play a song to see synced lyrics");
                }
                if (root.backend.offline) return i18n("Network lost — retrying automatically when reconnected");
                if (root.backend.retrying || root.backend.alt === "getting") return i18n("Fetching synced lyrics…");
                return i18n("No synced lyrics available yet");
            }
        }
    }

    // Previous / Next — the only buttons in this theme, near the bottom
    RowLayout {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Math.max(48, Math.round(root.height * 0.12))
        spacing: 36
        // Hidden until the mouse moves (the shell drives controlsActive).
        opacity: root.controlsActive ? 1.0 : 0.0
        enabled: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: 350; easing.type: Easing.OutCubic } }

        Item {
            width: 40
            height: 40

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 28
                height: 28
                source: "media-skip-backward"
                color: prevMouse.containsMouse ? "#000000" : Qt.rgba(0, 0, 0, 0.65)
            }

            MouseArea {
                id: prevMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: root.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                onClicked: {
                    root.wakeControls();
                    root.backend.previousTrack();
                }
            }
        }

        Item {
            width: 40
            height: 40

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 28
                height: 28
                source: "media-skip-forward"
                color: nextMouse.containsMouse ? "#000000" : Qt.rgba(0, 0, 0, 0.65)
            }

            MouseArea {
                id: nextMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: root.controlsActive ? Qt.PointingHandCursor : Qt.BlankCursor
                onClicked: {
                    root.wakeControls();
                    root.backend.nextTrack();
                }
            }
        }
    }
}
