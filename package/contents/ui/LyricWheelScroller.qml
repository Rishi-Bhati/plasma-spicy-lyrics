import QtQuick

// Wheel and touchpad scrolling for a lyric list. Qt's own wheel step (about 40 px a notch, or the
// tiny pixel delta some mice also send) crawls past lyric lines this big.
//  - Mouse wheel: `notchStep` px per notch (high-resolution wheels move in fractions of a notch).
//  - Touchpad: the fingers' movement times `touchpadGain`.
// The list then glides toward the target every frame, so fast spinning stays fluid.
Item {
    id: scroller
    width: 0
    height: 0
    visible: false

    required property Flickable flickable
    property real notchStep: 150
    property real touchpadGain: 3.0
    // Time constant of the glide, in seconds
    property real smoothing: 0.085
    property bool debug: false

    readonly property bool gliding: glide.running
    property real target: 0

    signal scrolled()

    readonly property real minY: flickable.originY - flickable.topMargin
    readonly property real maxY: Math.max(minY, flickable.originY + flickable.contentHeight
        + flickable.bottomMargin - flickable.height)

    function stop() {
        glide.running = false;
    }

    FrameAnimation {
        id: glide
        running: false
        onTriggered: {
            const f = scroller.flickable;
            const d = scroller.target - f.contentY;
            if (Math.abs(d) < 0.5) {
                f.contentY = scroller.target;
                running = false;
                return;
            }
            f.contentY += d * (1 - Math.exp(-Math.min(0.05, frameTime) / scroller.smoothing));
        }
    }

    property int logged: 0

    // Call from a WheelHandler declared in the list itself:
    //   WheelHandler { acceptedDevices: PointerDevice.AllDevices; onWheel: e => scroller.wheel(e) }
    function wheel(event) {
        const f = scroller.flickable;
        // Qt often calls every wheel a "touchpad" (on Wayland and in tests), and mice can send a
        // tiny pixel delta too, so the device type is not trusted: a scroll in whole notches
        // (multiples of 120) is a mouse wheel; one with a pixel delta otherwise is a touchpad.
        const notches = event.angleDelta.y !== 0 && event.angleDelta.y % 120 === 0;
        const touchpad = event.pixelDelta.y !== 0 && !notches;
        const delta = touchpad
            ? -event.pixelDelta.y * scroller.touchpadGain
            : -event.angleDelta.y / 120 * scroller.notchStep;
        if (scroller.debug && scroller.logged < 12) {
            scroller.logged += 1;
            console.info("spicylyrics wheel: device", event.device ? event.device.name : "?",
                "type", event.device ? event.device.type : -1, "angle", event.angleDelta.y,
                "pixel", event.pixelDelta.y, "->", Math.round(delta), "px");
        }
        if (delta === 0) {
            return;
        }
        const from = glide.running ? scroller.target : f.contentY;
        scroller.target = Math.max(scroller.minY, Math.min(scroller.maxY, from + delta));
        glide.running = true;
        event.accepted = true;
        scroller.scrolled();
    }
}
