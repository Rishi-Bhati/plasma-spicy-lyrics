import QtQuick

// Lookahead vocal melody ribbon: draws the singer's pitch (from the separated
// vocals stem, ~0.8 s ahead of playback) as a scrolling line. Points are
// scheduled by LyricBackend at the time they will be heard: points in the
// future render as a faint preview, points at/before now are bright.
Item {
    id: ribbon

    property var points: []
    property color lineColor: Qt.rgba(1, 1, 1, 1)

    onPointsChanged: canvas.requestPaint()

    Timer {
        interval: 50
        repeat: true
        running: ribbon.visible
        onTriggered: canvas.requestPaint()
    }

    Canvas {
        id: canvas
        anchors.fill: parent

        onPaint: {
            const ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            const pts = (ribbon.points || []).filter(p => p && p.midi > 0 && p.conf > 0.6);
            if (width < 10 || height < 10 || pts.length < 2) {
                return;
            }
            const now = Date.now();
            let lo = Infinity, hi = -Infinity;
            for (let i = 0; i < pts.length; i++) {
                lo = Math.min(lo, pts[i].midi);
                hi = Math.max(hi, pts[i].midi);
            }
            if (hi - lo < 6) {
                const mid = (hi + lo) / 2;
                lo = mid - 3;
                hi = mid + 3;
            }
            lo -= 2;
            hi += 2;
            const xOf = p => ((p.at - now + 1500) / 2700) * width;
            const yOf = p => height - ((p.midi - lo) / (hi - lo)) * height;

            ctx.lineWidth = 2.5;
            ctx.lineJoin = "round";
            ctx.lineCap = "round";
            for (let pass = 0; pass < 2; pass++) {
                const future = pass === 1;
                ctx.strokeStyle = Qt.rgba(ribbon.lineColor.r, ribbon.lineColor.g,
                                          ribbon.lineColor.b, future ? 0.35 : 0.9);
                ctx.beginPath();
                let pen = false;
                for (let i = 0; i < pts.length; i++) {
                    const p = pts[i];
                    if ((p.at > now) !== future) {
                        pen = false;
                        continue;
                    }
                    const x = xOf(p), y = yOf(p);
                    if (!pen) {
                        ctx.moveTo(x, y);
                        pen = true;
                    } else {
                        ctx.lineTo(x, y);
                    }
                    if (i + 1 < pts.length && pts[i + 1].at - p.at > 120) {
                        pen = false; // unvoiced gap: break the line
                    }
                }
                ctx.stroke();
            }

            // The NOW playhead, where preview ignites into the heard melody.
            const nx = ((0 + 1500) / 2700) * width;
            ctx.strokeStyle = Qt.rgba(ribbon.lineColor.r, ribbon.lineColor.g,
                                      ribbon.lineColor.b, 0.25);
            ctx.lineWidth = 1;
            ctx.beginPath();
            ctx.moveTo(nx, 0);
            ctx.lineTo(nx, height);
            ctx.stroke();
        }
    }
}
