import QtQuick
import QtTest
import "../package/contents/ui" as Widget

// SpicyWordLine wrapping of over-long lines.
// Run: /usr/lib/qt6/bin/qmltestrunner -platform offscreen -input tests/tst_wordline.qml
TestCase {
    name: "WordLineWrap"

    function toks(list, spaceAfterLast) {
        return list.map((t, i) => ({
            text: t, startNs: i * 100000000, endNs: (i + 1) * 100000000,
            hasSpaceAfter: spaceAfterLast && i === list.length - 1
        }));
    }

    // A credits-style run of syllables with no spaces between them is one word group
    // wider than the line: it must wrap at token boundaries, not overflow.
    Widget.SpicyWordLine {
        id: syllableLine
        width: 400
        maxWidth: 400
        fontSize: 48
        tokens: toks(["Ted", "dy", "Gei", "ger/", "Shawn", "Men", "des/", "Scott", "Har", "ris"], true)
    }

    // A single word token is never character-split, even in a column narrower than it
    // (it may overflow, but a sung word must not be chopped into pieces).
    Widget.SpicyWordLine {
        id: giantTokenLine
        width: 80
        maxWidth: 80
        fontSize: 48
        tokens: toks(["goes"], false)
    }

    // A normal spaced line still wraps at word boundaries within maxWidth.
    Widget.SpicyWordLine {
        id: normalLine
        width: 400
        maxWidth: 400
        fontSize: 48
        tokens: toks(["I", "wanna", "follow", "where", "she", "goes", "next"], false).map((t, i, a) => {
            t.hasSpaceAfter = i + 1 < a.length;
            return t;
        })
    }

    function test_syllableGroupWraps() {
        verify(syllableLine.contentWidth <= 401, "width " + syllableLine.contentWidth);
        verify(syllableLine.contentHeight > syllableLine.fontSize, "height " + syllableLine.contentHeight);
    }

    function test_wordNeverCharSplit() {
        compare(giantTokenLine.words.map(w => w.text).join(""), "goes");
    }

    function test_normalLineWrapsWithinWidth() {
        verify(normalLine.contentWidth <= 401, "width " + normalLine.contentWidth);
    }
}
