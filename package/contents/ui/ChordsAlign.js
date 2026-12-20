.pragma library

// Parses Ultimate Guitar-style chord sheets (inline [Chord] markers, standalone
// chord lines, and [Section] headers) and aligns them monotonically to synced
// lyric lines — including romanized Urdu/Hindi tabs against non-Latin lyrics.

var CHORD_CORE_RE = /^([A-G])([#b]?)((?:maj|min|dim|aug|sus|add|m|M|[0-9]+|[#b][0-9]+|\([^)]*\))*)(?:\/([A-G])([#b]?))?$/;
var NOTES_SHARP = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
var NOTE_TO_SEMI = {
    "C": 0, "B#": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3,
    "E": 4, "Fb": 4, "F": 5, "E#": 5, "F#": 6, "Gb": 6,
    "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11, "Cb": 11
};

function isChordToken(tok) {
    if (!tok || tok.length > 24) {
        return false;
    }
    return CHORD_CORE_RE.test(tok.trim());
}

function transposeText(text, semitones) {
    if (!text) {
        return "";
    }
    var shift = ((Math.round(Number(semitones) || 0) % 12) + 12) % 12;
    if (shift === 0) {
        return text;
    }
    return String(text).replace(/\[([^\[\]\n]{1,24})\]/g, function(full, token) {
        var m = CHORD_CORE_RE.exec(token);
        if (!m) {
            return full;
        }
        var rIdx = NOTE_TO_SEMI[m[1] + (m[2] || "")];
        if (rIdx === undefined) {
            return full;
        }
        var newRoot = NOTES_SHARP[(rIdx + shift) % 12];
        var qual = m[3] || "";
        if (m[4]) {
            var bIdx = NOTE_TO_SEMI[m[4] + (m[5] || "")];
            var newBass = bIdx !== undefined ? NOTES_SHARP[(bIdx + shift) % 12] : (m[4] + (m[5] || ""));
            return "[" + newRoot + qual + "/" + newBass + "]";
        }
        return "[" + newRoot + qual + "]";
    });
}

function normLatin(s) {
    return String(s || "")
        .replace(/\[[^\[\]]*\]/g, " ")
        .toLowerCase()
        .replace(/[^a-z0-9]+/g, " ")
        .replace(/\s+/g, " ")
        .trim();
}

function phoneticSkeleton(s) {
    var norm = normLatin(s);
    if (!norm) {
        return "";
    }
    var words = norm.split(" ");
    var out = [];
    for (var i = 0; i < words.length; i++) {
        var w = words[i];
        if (!w) {
            continue;
        }
        // Gentle transliteration equivalences for Hindi/Urdu romanizations.
        w = w.replace(/kh/g, "k")
             .replace(/gh/g, "g")
             .replace(/ph/g, "f")
             .replace(/bh/g, "b")
             .replace(/th/g, "t")
             .replace(/dh/g, "d")
             .replace(/chh/g, "c")
             .replace(/ch/g, "c")
             .replace(/sh/g, "s")
             .replace(/zh/g, "z")
             .replace(/ck/g, "k")
             .replace(/q/g, "k")
             .replace(/w/g, "v")
             .replace(/ee/g, "i")
             .replace(/oo/g, "u")
             .replace(/aa/g, "a")
             .replace(/ai|ei/g, "e")
             .replace(/au|ou/g, "o");
        // Collapse consecutive duplicates.
        var dedup = w.charAt(0);
        for (var j = 1; j < w.length; j++) {
            var ch = w.charAt(j);
            if (ch !== dedup.charAt(dedup.length - 1)) {
                dedup += ch;
            }
        }
        // Keep initial letter + consonants (drop interior vowels & silent h).
        var skel = dedup.charAt(0);
        for (var k = 1; k < dedup.length; k++) {
            var c = dedup.charAt(k);
            if ("aeiouh".indexOf(c) < 0 && c !== skel.charAt(skel.length - 1)) {
                skel += c;
            }
        }
        out.push(skel);
    }
    return out.join(" ");
}

function diceBigrams(a, b) {
    if (!a || !b) {
        return 0;
    }
    var sa = a.replace(/\s+/g, "");
    var sb = b.replace(/\s+/g, "");
    if (sa === sb) {
        return 1.0;
    }
    if (sa.length < 2 || sb.length < 2) {
        return sa === sb ? 1.0 : 0;
    }
    var map = Object.create(null);
    for (var i = 0; i < sa.length - 1; i++) {
        var bg = sa.substr(i, 2);
        map[bg] = (map[bg] || 0) + 1;
    }
    var hits = 0;
    for (var j = 0; j < sb.length - 1; j++) {
        var bg2 = sb.substr(j, 2);
        var cnt = map[bg2];
        if (cnt > 0) {
            map[bg2] = cnt - 1;
            hits += 1;
        }
    }
    return (2.0 * hits) / ((sa.length - 1) + (sb.length - 1));
}

function computeChordWordPositions(cleanText, chords) {
    var words = [];
    var re = /\S+/g;
    var m;
    while ((m = re.exec(cleanText)) !== null) {
        words.push({ start: m.index, end: m.index + m[0].length });
    }
    var totalLen = Math.max(1, cleanText.length);
    var wordCount = words.length;
    var out = [];
    for (var i = 0; i < chords.length; i++) {
        var c = chords[i];
        var pos = Math.max(0, Math.min(cleanText.length, c.pos));
        var wIdx = 0;
        var wFrac = 0;
        if (wordCount > 0) {
            var placed = false;
            for (var w = 0; w < wordCount; w++) {
                var span = words[w];
                if (pos < span.start) {
                    wIdx = w;
                    wFrac = 0;
                    placed = true;
                    break;
                }
                if (pos <= span.end) {
                    wIdx = w;
                    wFrac = (pos - span.start) / Math.max(1, span.end - span.start);
                    placed = true;
                    break;
                }
            }
            if (!placed) {
                wIdx = wordCount - 1;
                wFrac = 1.0;
            }
        }
        out.push({
            name: c.name,
            pos: pos,
            ratio: pos / totalLen,
            wordIdx: wIdx,
            wordFrac: wFrac,
            wordCount: wordCount,
            wordRatio: wordCount > 1 ? wIdx / (wordCount - 1) : 0
        });
    }
    return out;
}

function parseSheet(text) {
    if (!text) {
        return [];
    }
    var rawLines = String(text).replace(/\r\n?/g, "\n").split("\n");
    var result = [];
    var currentSection = "";

    for (var i = 0; i < rawLines.length; i++) {
        var raw = rawLines[i];
        var trimmed = raw.trim();
        if (trimmed === "") {
            result.push({
                index: i,
                raw: raw,
                kind: "blank",
                text: "",
                section: currentSection,
                label: "",
                norm: "",
                skel: "",
                chords: []
            });
            continue;
        }

        var secMatch = /^\[([^\[\]]+)\]$/.exec(trimmed);
        if (secMatch && !isChordToken(secMatch[1])) {
            currentSection = secMatch[1].trim();
            result.push({
                index: i,
                raw: raw,
                kind: "section",
                text: currentSection,
                section: currentSection,
                label: currentSection,
                norm: "",
                skel: "",
                chords: []
            });
            continue;
        }

        // Extract [Chord] markers and plain text in one pass.
        var tokenRe = /\[([^\[\]]{1,24})\]/g;
        var last = 0;
        var plainParts = [];
        var rawPlain = "";
        var chordsRaw = [];
        var tm;
        while ((tm = tokenRe.exec(raw)) !== null) {
            var between = raw.slice(last, tm.index);
            if (between) {
                plainParts.push(between);
                rawPlain += between;
            }
            var inner = tm[1].trim();
            if (isChordToken(inner)) {
                chordsRaw.push({ name: inner, rawPos: rawPlain.length });
            } else {
                plainParts.push(tm[0]);
                rawPlain += tm[0];
            }
            last = tokenRe.lastIndex;
        }
        var tail = raw.slice(last);
        if (tail) {
            plainParts.push(tail);
            rawPlain += tail;
        }

        // Check if this is a standalone chord progression line.
        var leftover = rawPlain
            .replace(/\b(?:N\.C\.|NC|x\d+)\b/gi, "")
            .replace(/[\s|\/\-·.,:()[\]]+/g, "");
        if (chordsRaw.length > 0 && leftover === "") {
            var standChords = [];
            for (var ci = 0; ci < chordsRaw.length; ci++) {
                standChords.push({
                    name: chordsRaw[ci].name,
                    pos: ci,
                    ratio: chordsRaw.length > 1 ? ci / (chordsRaw.length - 1) : 0,
                    wordIdx: ci,
                    wordFrac: 0,
                    wordCount: chordsRaw.length,
                    wordRatio: chordsRaw.length > 1 ? ci / (chordsRaw.length - 1) : 0
                });
            }
            result.push({
                index: i,
                raw: raw,
                kind: "chords",
                text: standChords.map(function(c) { return c.name; }).join("  "),
                section: currentSection,
                label: "",
                norm: "",
                skel: "",
                chords: standChords
            });
            continue;
        }

        // Collapse leading/trailing and multi-space gaps while remapping chord offsets.
        var mapped = [];
        for (var k = 0; k < chordsRaw.length; k++) {
            mapped.push({ name: chordsRaw[k].name, rawPos: chordsRaw[k].rawPos, pos: 0 });
        }
        var clean = "";
        var prevSpace = true;
        var ptr = 0;
        for (var p = 0; p < rawPlain.length; p++) {
            while (ptr < mapped.length && mapped[ptr].rawPos === p) {
                mapped[ptr].pos = clean.length;
                ptr += 1;
            }
            var ch = rawPlain.charAt(p);
            var isSp = /\s/.test(ch);
            if (isSp) {
                if (!prevSpace) {
                    clean += " ";
                    prevSpace = true;
                }
            } else {
                clean += ch;
                prevSpace = false;
            }
        }
        if (clean.length > 0 && clean.charAt(clean.length - 1) === " ") {
            clean = clean.slice(0, -1);
        }
        while (ptr < mapped.length) {
            mapped[ptr].pos = clean.length;
            ptr += 1;
        }

        var norm = normLatin(clean);
        if (norm === "" && mapped.length === 0) {
            result.push({
                index: i,
                raw: raw,
                kind: "blank",
                text: "",
                section: currentSection,
                label: "",
                norm: "",
                skel: "",
                chords: []
            });
            continue;
        }

        result.push({
            index: i,
            raw: raw,
            kind: "lyric",
            text: clean,
            section: currentSection,
            label: "",
            norm: norm,
            skel: phoneticSkeleton(clean),
            chords: computeChordWordPositions(clean, mapped)
        });
    }
    return result;
}

function candidateScore(candNorm, candSkel, sheetLine) {
    if (!candNorm || !sheetLine.norm) {
        return 0;
    }
    var aLen = candNorm.replace(/\s+/g, "").length;
    var bLen = sheetLine.norm.replace(/\s+/g, "").length;
    if (aLen === 0 || bLen === 0) {
        return 0;
    }
    var ratio = Math.min(aLen, bLen) / Math.max(aLen, bLen);
    if (ratio < 0.30) {
        return 0;
    }
    var sNorm = diceBigrams(candNorm, sheetLine.norm);
    var sSkel = diceBigrams(candSkel, sheetLine.skel);
    var best = Math.max(sNorm, sSkel * 0.94);
    // Boost exact substring matches on longer lines (handles trailing ad-libs).
    if (Math.min(aLen, bLen) >= 8 && (candNorm.indexOf(sheetLine.norm) >= 0 || sheetLine.norm.indexOf(candNorm) >= 0)) {
        best = Math.max(best, 0.88);
    }
    return best;
}

function lyricMatchScore(prepLyric, sheetLine) {
    var best = 0;
    if (prepLyric.textNorm) {
        var s1 = candidateScore(prepLyric.textNorm, prepLyric.textSkel, sheetLine);
        if (s1 > best) {
            best = s1;
        }
    }
    if (prepLyric.romanNorm) {
        var s2 = candidateScore(prepLyric.romanNorm, prepLyric.romanSkel, sheetLine);
        if (s2 > best) {
            best = s2;
        }
    }
    return best;
}

function align(lines, sheetText) {
    var sheetLines = parseSheet(sheetText);
    var nL = Array.isArray(lines) ? lines.length : 0;
    var nS = sheetLines.length;
    var byLyricIndex = new Array(nL);
    var lyricToSheet = new Array(nL);
    var sheetToLyric = new Array(nS);
    var i;
    for (i = 0; i < nL; i++) {
        byLyricIndex[i] = null;
        lyricToSheet[i] = -1;
    }
    for (i = 0; i < nS; i++) {
        sheetToLyric[i] = -1;
    }
    if (nL === 0 || nS === 0) {
        return {
            sheetLines: sheetLines,
            byLyricIndex: byLyricIndex,
            lyricToSheet: lyricToSheet,
            sheetToLyric: sheetToLyric
        };
    }

    // Prepare candidate lyric entries (skip empty/interlude lines for text matching).
    var lItems = [];
    for (i = 0; i < nL; i++) {
        var ln = lines[i];
        if (!ln) {
            continue;
        }
        var tNorm = normLatin(ln.text || "");
        var rNorm = normLatin(ln.roman || "");
        if (tNorm === "" && rNorm === "") {
            continue;
        }
        lItems.push({
            idx: i,
            textNorm: tNorm,
            textSkel: phoneticSkeleton(ln.text || ""),
            romanNorm: rNorm,
            romanSkel: phoneticSkeleton(ln.roman || "")
        });
    }

    var sItems = [];
    for (i = 0; i < nS; i++) {
        if (sheetLines[i].kind === "lyric" && sheetLines[i].norm !== "") {
            sItems.push(sheetLines[i]);
        }
    }

    var m = lItems.length;
    var n = sItems.length;
    if (m === 0 || n === 0) {
        return {
            sheetLines: sheetLines,
            byLyricIndex: byLyricIndex,
            lyricToSheet: lyricToSheet,
            sheetToLyric: sheetToLyric
        };
    }

    // Order-preserving DP maximizing sum(score - MIN_SCORE) for matched pairs.
    var MIN_SCORE = 0.44;
    var stride = n + 1;
    var dp = new Float32Array((m + 1) * stride);
    var bt = new Uint8Array((m + 1) * stride); // 1 = skip L, 2 = skip S, 3 = match
    for (var a = 1; a <= m; a++) {
        var rowOff = a * stride;
        var prevOff = (a - 1) * stride;
        var li = lItems[a - 1];
        for (var b = 1; b <= n; b++) {
            var up = dp[prevOff + b];
            var left = dp[rowOff + b - 1];
            var best = up;
            var dir = 1;
            if (left > best) {
                best = left;
                dir = 2;
            }
            var sc = lyricMatchScore(li, sItems[b - 1]);
            if (sc >= MIN_SCORE) {
                var diag = dp[prevOff + b - 1] + (sc - MIN_SCORE + 0.05);
                if (diag > best) {
                    best = diag;
                    dir = 3;
                }
            }
            dp[rowOff + b] = best;
            bt[rowOff + b] = dir;
        }
    }

    // Backtrack matches in chronological order.
    var pairs = [];
    var r = m;
    var c = n;
    while (r > 0 && c > 0) {
        var d = bt[r * stride + c];
        if (d === 3) {
            pairs.push({ lIdx: lItems[r - 1].idx, sIdx: sItems[c - 1].index });
            r -= 1;
            c -= 1;
        } else if (d === 1) {
            r -= 1;
        } else {
            c -= 1;
        }
    }
    pairs.reverse();

    var lastSectionSeen = "";
    for (i = 0; i < pairs.length; i++) {
        var pr = pairs[i];
        var sl = sheetLines[pr.sIdx];
        lyricToSheet[pr.lIdx] = pr.sIdx;
        sheetToLyric[pr.sIdx] = pr.lIdx;
        var usedSection = sl.section && sl.section !== lastSectionSeen ? sl.section : "";
        if (sl.section) {
            lastSectionSeen = sl.section;
        }
        byLyricIndex[pr.lIdx] = {
            sheetIndex: pr.sIdx,
            endSheetIndex: pr.sIdx,
            kind: "lyric",
            section: usedSection,
            chords: sl.chords.slice(),
            leadChords: [],
            leadSection: "",
            plainText: sl.text
        };
    }

    // Merge consecutive UG sheet lines that got combined into one synced lyric line
    // (common in Urdu/Hindi songs, e.g. two short tab lines = one timed lyric line).
    for (i = 0; i < pairs.length; i++) {
        var curL = pairs[i].lIdx;
        var curS = pairs[i].sIdx;
        var nextBoundS = (i + 1 < pairs.length) ? pairs[i + 1].sIdx : nS;
        var entry = byLyricIndex[curL];
        if (!entry || curS + 1 >= nextBoundS) {
            continue;
        }
        var nxtSl = sheetLines[curS + 1];
        if (!nxtSl || nxtSl.kind !== "lyric" || nxtSl.chords.length === 0) {
            continue;
        }
        var lnData = lines[curL];
        var candStr = normLatin(lnData.text || "") || normLatin(lnData.roman || "");
        var candSk = phoneticSkeleton(lnData.text || "") || phoneticSkeleton(lnData.roman || "");
        var curSl = sheetLines[curS];
        var combinedLen = curSl.norm.replace(/\s+/g, "").length + nxtSl.norm.replace(/\s+/g, "").length;
        var lyricLen = candStr.replace(/\s+/g, "").length;
        if (lyricLen < curSl.norm.replace(/\s+/g, "").length * 1.45 || combinedLen > lyricLen * 1.55) {
            continue;
        }
        var mergedNorm = (curSl.norm + " " + nxtSl.norm).trim();
        var mergedSkel = (curSl.skel + " " + nxtSl.skel).trim();
        var scoreOne = Math.max(diceBigrams(candStr, curSl.norm), diceBigrams(candSk, curSl.skel) * 0.94);
        var scoreTwo = Math.max(diceBigrams(candStr, mergedNorm), diceBigrams(candSk, mergedSkel) * 0.94);
        if (scoreTwo > scoreOne + 0.08) {
            var mergedText = entry.plainText + " " + nxtSl.text;
            var offset = entry.plainText.length + 1;
            var rawMerged = [];
            for (var c1 = 0; c1 < entry.chords.length; c1++) {
                rawMerged.push({ name: entry.chords[c1].name, pos: entry.chords[c1].pos });
            }
            for (var c2 = 0; c2 < nxtSl.chords.length; c2++) {
                rawMerged.push({ name: nxtSl.chords[c2].name, pos: offset + nxtSl.chords[c2].pos });
            }
            entry.plainText = mergedText;
            entry.chords = computeChordWordPositions(mergedText, rawMerged);
            entry.endSheetIndex = curS + 1;
            sheetToLyric[curS + 1] = curL;
        }
    }

    // Attach standalone chord lines (Intro / Interlude / Outro) between matched pairs.
    function attachStandalone(sFrom, sTo, lFrom, lTo, preferPrev) {
        var stand = [];
        for (var si = sFrom; si < sTo; si++) {
            if (sheetLines[si].kind === "chords" && sheetLines[si].chords.length > 0) {
                stand.push(sheetLines[si]);
            }
        }
        if (stand.length === 0) {
            return;
        }
        var sec = stand[0].section || "";
        var names = [];
        for (var k = 0; k < stand.length; k++) {
            for (var cj = 0; cj < stand[k].chords.length; cj++) {
                names.push(stand[k].chords[cj].name);
            }
        }
        // Prefer an empty/instrumental lyric line inside (lFrom..lTo).
        var emptyIdx = -1;
        for (var li = lFrom; li < lTo; li++) {
            var lnObj = lines[li];
            var hasText = lnObj && (String(lnObj.text || "").trim() !== "" || (lnObj.tokens && lnObj.tokens.length > 0));
            if (!hasText && !byLyricIndex[li]) {
                emptyIdx = li;
                if (!preferPrev) {
                    break;
                }
            }
        }
        if (emptyIdx >= 0) {
            var targetSheetIdx = stand[0].index;
            lyricToSheet[emptyIdx] = targetSheetIdx;
            sheetToLyric[targetSheetIdx] = emptyIdx;
            byLyricIndex[emptyIdx] = {
                sheetIndex: targetSheetIdx,
                kind: "chords",
                section: sec,
                chords: names.map(function(nm, idx) {
                    return { name: nm, pos: idx, ratio: names.length > 1 ? idx / (names.length - 1) : 0 };
                }),
                leadChords: [],
                leadSection: "",
                plainText: names.join(" ")
            };
        } else if (!preferPrev && lTo < nL && byLyricIndex[lTo]) {
            byLyricIndex[lTo].leadChords = names;
            byLyricIndex[lTo].leadSection = sec;
        } else if (preferPrev && lFrom > 0 && byLyricIndex[lFrom - 1]) {
            byLyricIndex[lFrom - 1].tailChords = names;
            byLyricIndex[lFrom - 1].tailSection = sec;
        }
    }

    if (pairs.length > 0) {
        attachStandalone(0, pairs[0].sIdx, 0, pairs[0].lIdx, false);
        for (i = 0; i < pairs.length - 1; i++) {
            var afterS = (byLyricIndex[pairs[i].lIdx] ? byLyricIndex[pairs[i].lIdx].endSheetIndex : pairs[i].sIdx) + 1;
            attachStandalone(afterS, pairs[i + 1].sIdx, pairs[i].lIdx + 1, pairs[i + 1].lIdx, false);
        }
        var lastAfterS = (byLyricIndex[pairs[pairs.length - 1].lIdx]
            ? byLyricIndex[pairs[pairs.length - 1].lIdx].endSheetIndex
            : pairs[pairs.length - 1].sIdx) + 1;
        attachStandalone(lastAfterS, nS, pairs[pairs.length - 1].lIdx + 1, nL, true);
    }

    return {
        sheetLines: sheetLines,
        byLyricIndex: byLyricIndex,
        lyricToSheet: lyricToSheet,
        sheetToLyric: sheetToLyric
    };
}
