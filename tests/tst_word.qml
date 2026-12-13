import QtQuick
import QtTest
import "../package/contents/ui/WordEngine.js" as Word
import "../package/contents/ui/WordGrammar.js" as Grammar

// qmltestrunner -platform offscreen -input tests/tst_word.qml
TestCase {
    name: "WordTheme"

    function rulesOf(text) {
        return Grammar.check([text.split(" ")]).lines[0].map(m => m.rule);
    }

    function test_marked_data() {
        return [
            ["She don't love me", "Subject-Verb Agreement"],
            ["We was young and dumb", "Subject-Verb Agreement"],
            ["There's two of us", "Subject-Verb Agreement"],
            ["I can't get no satisfaction", "Double Negation"],
            ["If I was your boyfriend", "Subjunctive"],
            ["I been waiting for you", "Verb Form"],
            ["You should of known", "Verb Form"],
            ["Who do you love", "Pronoun Use"],
            ["Me and my girl went home", "Pronoun Use"],
            ["The one that got away", "Fragment"],
            ["I don't care, I love it", "Comma Splice"],
            ["Your gonna be sorry", "Commonly Confused Words"],
            ["It took a hour", "Article"],
            ["I went to the the moon", "Repeated Word"],
            ["I am definately here", "Spelling"],
            ["I keep runnin' home", "Spelling"],
            ["I'm gonna go home", "Colloquialism"],
        ].map(r => ({ tag: r[0], rule: r[1] }));
    }
    function test_marked(data) {
        verify(rulesOf(data.tag).indexOf(data.rule) >= 0, data.tag + ": " + rulesOf(data.tag));
    }

    function test_clean_data() {
        return ["Let it go and make it stop", "Did he go home?", "The way I love you is true", "Baby don't go",
            "We found love in a hopeless place", "Is this the real life?", "When I'm lonely, I think of you",
            "He says she knows", "She sells sea shells", "Я тебя люблю очень сильно"].map(t => ({ tag: t }));
    }
    function test_clean(data) {
        compare(rulesOf(data.tag).join(), "");
    }

    // One line per array of [word, start, end] in seconds
    function song(lines) {
        return lines.map((words, i) => ({
            index: i, text: words.map(w => w[0]).join(" "), timeNs: words[0][1] * 1e9,
            tokens: words.map((w, j) => ({ text: w[0], startNs: w[1] * 1e9, endNs: w[2] * 1e9, hasSpaceAfter: j + 1 < words.length }))
        }));
    }
    function build(lines) {
        return Word.buildDocument(song(lines), { title: "Song", byline: "by Someone" }, (text, font) => text.length * 12);
    }
    function screenAt(doc, seconds) {
        const step = doc.steps[Word.stepAt(doc, seconds * 1e9, 0)];
        return Word.rowView(doc, step.row, step, (t, f) => t.length * 12).words.map(w => w.text).join(" ");
    }

    function test_heldWordIsMisspelledAndFixed() {
        const doc = build([[["I", 5, 5.3], ["remember", 5.3, 8], ["you", 8, 8.3]]]);
        const wrong = doc.steps.filter(s => s.wrong);
        verify(wrong.length > 0);
        for (const s of wrong) verify(s.t > 5.3e9 && s.t < 8e9);
        compare(screenAt(doc, 7.95), "I remember");
        compare(screenAt(doc, 9), "I remember you");
    }

    function test_quickWordsAreTypedStraight() {
        const doc = build([[["I", 5, 5.2], ["remember", 5.2, 5.5], ["you", 5.5, 5.7]], [["now", 5.8, 6]]]);
        compare(doc.steps.filter(s => s.wrong && s.t < 5.8e9).length, 0);
        compare(screenAt(doc, 5.49), "I remember");
        compare(screenAt(doc, 5.79), ""); // already on the new line
    }

    function test_fewMistakesPerSong_data() {
        return [{ tag: "a few held words", held: 10 }, { tag: "every word held", held: 1 }];
    }
    function test_fewMistakesPerSong(data) {
        const lines = [];
        for (let i = 0; i < 100; i++) lines.push([["remember", 3 + i * 2, 3 + i * 2 + (i % data.held === 0 ? 1.7 : .3)]]);
        const doc = build(lines);
        const count = doc.steps.filter((s, i) => s.wrong && !doc.steps[i - 1].wrong).length;
        verify(count >= 4 && count <= 8, count);
    }

    function test_leftAligned() {
        const doc = build([[["Hello", 5, 5.3], ["there", 5.3, 5.6]]]);
        const step = doc.steps[Word.stepAt(doc, 9e9, 0)];
        compare(Word.rowView(doc, step.row, step, () => 0).words[0].x, 0);
    }

    function test_cameraKeepsLineInView() {
        const half = 284;
        for (const text of ["Oh", "I wish I knew", "I wish I knew, I wish I knew you wanted me"]) {
            const doc = build([text.split(" ").map((w, i) => [w, 5 + i * .3, 5.3 + i * .3])]);
            const row = doc.rows[doc.steps[doc.steps.length - 1].row];
            let before = -Infinity;
            for (const caret of [0, row.width / 2, row.width]) {
                const camera = Word.cameraAt(row, caret, half);
                const x = half + caret - camera;
                verify(half - camera >= 30);            // start of the line
                verify(x > 30 && x < 2 * half - 30);    // cursor
                verify(x > before);                     // travels to the right
                before = x;
            }
        }
    }

    function test_pagesAndOrder() {
        const lines = [];
        for (let i = 0; i < 40; i++) lines.push([["Line", 3 + i * 2, 3.4 + i * 2], ["number", 3.4 + i * 2, 4 + i * 2]]);
        const doc = build(lines);
        verify(doc.pages >= 4);
        for (let i = 1; i < doc.steps.length; i++) verify(doc.steps[i].t >= doc.steps[i - 1].t);
        for (const row of doc.rows) {
            const bottom = row.y - row.page * (Word.PAGE_H + Word.PAGE_GAP) + row.h;
            verify(bottom <= Word.PAGE_H - Word.MARGIN_Y);
        }
    }
}
