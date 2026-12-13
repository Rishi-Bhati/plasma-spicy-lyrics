import QtCore
import QtQuick
import QtTest
import QtWebSockets
import "../package/contents/ui" as Widget

// The widget's LyricBackend with its real helpers and a pretend music player.
// Run through tests/test_backend.py, which provides the private D-Bus session, the player
// (commands go to `dir`/fifo) and a folder with lyrics.
TestCase {
    id: test
    name: "Backend"

    readonly property string dir: StandardPaths.writableLocation(StandardPaths.GenericDataLocation).toString()
        .replace("file://", "").replace(/\/data$/, "")

    Widget.LyricBackend {
        id: backend
        lyricsSaveDir: test.dir + "/lyrics"
    }

    Widget.RunCommand {
        id: shell
    }
    property int seq: 0
    function player(props) {
        shell.run("echo " + backend.shellQuote(JSON.stringify({ set: props })) + " > " + backend.shellQuote(dir + "/fifo") + " # " + (seq++));
    }

    readonly property var sung: backend.lines.filter(l => l.text !== "") // without the pause at the start

    WebSocket {
        id: stranger
    }

    function init() {
        player({ title: "Song", status: "Playing", quirk: "", position_ms: 10000, length_ms: 60000 });
        wait(250); // let it arrive, even if everything looks right already
        tryVerify(() => backend.title === "Song" && backend.isPlaying && sung.length === 3, 8000);
        tryVerify(() => Math.abs(backend.audioPosNs / 1e6 - 10000) < 3000, 3000);
        tryVerify(() => backend.clockRunning, 3000);
    }

    // True if the lyric clock moves
    function moving() {
        const a = backend.displayPosNs;
        wait(300);
        return backend.displayPosNs - a > 50000000;
    }

    function test_lyrics() {
        compare(sung[1].text, "Second line here");
        verify(backend.fromStore);
        compare(backend.alt, "lyric");
        verify(moving());
    }

    function test_pause_and_play() {
        backend.playPause();
        verify(!backend.isPlaying); // at once
        tryCompare(backend, "sourceStatus", "Paused", 2000);
        verify(!moving());
        wait(4500); // longer than any hold
        verify(!backend.isPlaying);

        backend.playPause();
        verify(backend.isPlaying);
        tryCompare(backend, "sourceStatus", "Playing", 2000);
        verify(moving());
        wait(4500);
        verify(backend.clockRunning);
    }

    function test_paused_in_the_player() {
        player({ status: "Paused" });
        tryVerify(() => !backend.isPlaying, 2000);
        verify(!moving());
        compare(backend.alt, "paused");
    }

    // The reported bug: lyrics scrolled on although the player did not play.
    function test_player_refuses_to_play() {
        player({ status: "Paused" });
        tryVerify(() => !backend.isPlaying, 2000);
        player({ quirk: "stuck" });
        wait(100);
        backend.playPause();
        verify(backend.isPlaying);
        verify(!moving(), "lyrics move without music");
        tryVerify(() => !backend.isPlaying, 4000); // and the button says so
        verify(!moving());
    }

    function test_player_refuses_to_pause() {
        player({ quirk: "stuck" });
        wait(100);
        backend.playPause();
        verify(!backend.isPlaying);
        tryVerify(() => backend.isPlaying, 4000);
        tryVerify(() => Math.abs(backend.displayPosNs - backend.expectedPosNs()) < 100000000, 1000);
        verify(moving());
    }

    function test_fast_clicks() {
        for (let i = 0; i < 6; i++) { // an even number: plays on
            backend.playPause();
            wait(40);
        }
        wait(1200);
        verify(backend.clockRunning);
        verify(moving());
    }

    function test_seek() {
        backend.seekToSeconds(30);
        verify(Math.abs(backend.audioPosNs / 1e9 - 30) < 0.3);
        wait(1500);
        verify(Math.abs(backend.audioPosNs / 1e9 - 31.5) < 0.4, backend.audioPosNs / 1e9);
        compare(backend.lines[backend.activeLineIndex].text, "Third line here");
        backend.seekToLine(backend.lines.findIndex(l => l.text === "Second line here"));
        wait(1000);
        compare(backend.lines[backend.activeLineIndex].text, "Second line here");
    }

    function test_song_change() {
        player({ title: "Other", position_ms: 500 });
        tryVerify(() => backend.title === "Other", 2000);
        verify(sung.length === 0 || sung[0].text === "Another song"); // never the old lyrics
        tryVerify(() => sung.length === 2, 3000);
        compare(sung[0].text, "Another song");
    }

    function test_profanity_filter() {
        backend.profanityFilter = "partial";
        compare(sung[2].text, "Third line here");
        player({ title: "Other", position_ms: 500 });
        tryVerify(() => sung.length === 2, 3000);
        compare(sung[1].text, "What the f**k");
        backend.profanityFilter = "none";
        compare(sung[1].text, "What the fuck");
    }

    function test_stranger_is_ignored() {
        stranger.url = backend.serverUrl.replace(/\/[^\/]*$/, "/");
        stranger.active = true;
        tryVerify(() => stranger.status === WebSocket.Open || stranger.status === WebSocket.Closed, 2000);
        stranger.sendTextMessage('{"type":"pid","pid":"1; touch ' + dir + '/pwned"}');
        stranger.sendTextMessage('{"type":"tick","id":"x","info":{"title":"Hacked","status":"Playing"}}');
        tryCompare(stranger, "status", WebSocket.Closed, 2000);
        compare(backend.title, "Song");
        verify(backend.mprisSocket !== null);
    }

    function test_bridge_is_restarted() {
        const pid = backend.bridgePid;
        verify(pid > 1);
        shell.run("kill -9 " + pid);
        tryVerify(() => backend.bridgePid > 1 && backend.bridgePid !== pid, 5000);
        // ... once, and not over and over
        const now = backend.bridgePid;
        wait(2500);
        compare(backend.bridgePid, now);
        backend.startBridge(); // a restart on purpose
        tryVerify(() => backend.bridgePid > 1 && backend.bridgePid !== now, 3000);
        const third = backend.bridgePid;
        wait(3000);
        compare(backend.bridgePid, third);
        verify(!backend.helperBroken);
    }
}
