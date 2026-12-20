import QtQuick
import QtTest
import "../package/contents/ui" as Widget

// CinemaWindow holds an idle/sleep inhibitor while it exists.
// Run: /usr/lib/qt6/bin/qmltestrunner -platform offscreen -input tests/tst_cinema_inhibit.qml
TestCase {
    id: testCase
    name: "CinemaInhibit"

    QtObject {
        id: stubBackend
        property string title: ""
        property var lines: []
        property double displayPosNs: 0
        property int activeLineIndex: -1
        property string alt: ""
        property bool retrying: false
        property bool hasTrack: false
        property string artistsDisplay: ""
        property double karaokeDelayMs: 0
        property string karaokeState: "off"
        property string karaokeTip: ""
        property bool karaokeWanted: false
    }

    QtObject {
        id: stubRoot
        property bool cinemaOpen: true
    }

    Component {
        id: cinemaComponent
        Widget.CinemaWindow {
            backend: stubBackend
            mainRoot: stubRoot
        }
    }

    function test_inhibitor_starts_and_stops() {
        const win = cinemaComponent.createObject(testCase);
        verify(win !== null, "CinemaWindow created");
        wait(1500);
        verify(win.inhibitPid > 0, "inhibitor pid: " + win.inhibitPid);
        wait(4000); // idleTimer (3.2s) fades controls
        verify(!win.controlsActive, "controls faded after idle");
        win.destroy();
        wait(500);
    }
}
