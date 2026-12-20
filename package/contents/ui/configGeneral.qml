import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: root

    property alias cfg_players: playersField.text
    property string cfg_profanityFilter
    property alias cfg_panelWidth: panelWidthSpin.value
    property alias cfg_panelFontSize: panelFontSizeSpin.value
    property string cfg_panelTextAlign
    property alias cfg_panelMotion: panelMotionSlider.value
    property string cfg_cinemaTheme
    property int cfg_maxFps
    property alias cfg_hideWhenIdle: hideWhenIdleCheck.checked
    property alias cfg_lyricOffsetMs: lyricOffsetSpin.value
    property alias cfg_spotifyEnabled: spotifyEnabledCheck.checked
    property alias cfg_spotifyClientId: spotifyClientIdField.text
    property alias cfg_spotifyClientSecret: spotifyClientSecretField.text
    property alias cfg_spotifyRedirectUri: spotifyRedirectField.text
    property alias cfg_saveLyrics: saveLyricsCheck.checked
    property alias cfg_lyricsSaveDir: lyricsDirField.text
    property alias cfg_karaokePython: karaokePythonField.text
    property string cfg_karaokeEngine

    readonly property string defaultLyricsDir: "~/.local/share/plasma-spicy-lyrics/lyrics"
    readonly property string storeScriptPath: Qt.resolvedUrl("tools/lyricsStore.py").toString().replace(/^file:\/\//, "")
    property string lyricsStoreInfo: ""
    property string lyricsResolvedDir: ""
    property int statsSeq: 0
    property int savedOffsetCount: 0

    property string spotifyAuthState: ""
    property bool spotifyAuthBusy: false
    readonly property string spotifyScriptPath: Qt.resolvedUrl("tools/spotifyDirect.py").toString().replace(/^file:\/\//, "")

    readonly property string karaokeScriptPath: Qt.resolvedUrl("tools/karaoke.py").toString().replace(/^file:\/\//, "")
    property string karaokeCheckState: ""
    property bool karaokeCheckBusy: false
    property string karaokeCheckCmd: ""
    property int karaokeCheckSeq: 0

    function shellQuote(value) {
        return "'" + String(value).replace(/'/g, "'\\''") + "'";
    }

    function testKaraokeSetup() {
        const raw = karaokePythonField.text.trim();
        let pyCmd = "python3";
        if (raw !== "") {
            if (raw === "~") {
                pyCmd = "\"$HOME\"";
            } else if (raw.indexOf("~/") === 0) {
                pyCmd = "\"$HOME/" + raw.slice(2).replace(/(["\\$`])/g, "\\$1") + "\"";
            } else {
                pyCmd = shellQuote(raw);
            }
        }
        karaokeCheckSeq += 1;
        karaokeCheckBusy = true;
        karaokeCheckState = i18n("Checking…");
        karaokeCheckCmd = pyCmd + " " + shellQuote(karaokeScriptPath) + " --check # " + karaokeCheckSeq;
        karaokeCheckRunner.run(karaokeCheckCmd);
    }

    function checkSpotifyAuth() {
        const cid = spotifyClientIdField.text.trim();
        if (cid === "") {
            spotifyAuthState = "Enter Client ID first";
            return;
        }
        statusRunner.run("python3 " + shellQuote(spotifyScriptPath) + " --status " + shellQuote(cid));
    }

    function authorizeSpotify() {
        const cid = spotifyClientIdField.text.trim();
        if (cid === "") {
            spotifyAuthState = "Client ID is required";
            return;
        }
        spotifyAuthBusy = true;
        spotifyAuthState = "Waiting for Spotify browser login…";
        const sec = spotifyClientSecretField.text.trim();
        const red = spotifyRedirectField.text.trim() || "http://127.0.0.1:8898/login";
        authRunner.run(
            "python3 " + shellQuote(spotifyScriptPath)
            + " --auth " + shellQuote(cid)
            + " " + shellQuote(sec)
            + " " + shellQuote(red)
        );
    }

    Component.onCompleted: {
        checkSpotifyAuth();
        refreshLyricsStats();
    }

    function effectiveLyricsDir() {
        const d = lyricsDirField.text.trim();
        return d !== "" ? d : defaultLyricsDir;
    }

    // Creates the folder if needed and reports the resolved path + saved-track count.
    function refreshLyricsStats() {
        statsSeq += 1;
        statsRunner.run("python3 " + shellQuote(storeScriptPath) + " stats --dir " + shellQuote(effectiveLyricsDir())
            + " --tag " + statsSeq);
    }

    RunCommand {
        id: statsRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            try {
                const res = JSON.parse(String(stdout || "").trim());
                if (res.error) {
                    root.lyricsStoreInfo = i18n("Cannot use this folder: %1", res.error);
                    root.lyricsResolvedDir = "";
                    return;
                }
                root.lyricsResolvedDir = String(res.dir || "");
                root.lyricsStoreInfo = i18np("%1 saved track", "%1 saved tracks", Number(res.count || 0));
                root.savedOffsetCount = Number(res.offsets || 0);
            } catch (e) {
                root.lyricsStoreInfo = "";
            }
        }
    }

    RunCommand {
        id: offsetClearRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            root.refreshLyricsStats();
        }
    }

    FolderDialog {
        id: lyricsDirDialog
        title: i18n("Choose a folder for saved lyrics")
        currentFolder: root.lyricsResolvedDir !== "" ? "file://" + root.lyricsResolvedDir : ""
        onAccepted: {
            const url = selectedFolder.toString();
            lyricsDirField.text = decodeURIComponent(url.replace(/^file:\/\//, ""));
            root.refreshLyricsStats();
        }
    }

    RunCommand {
        id: statusRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            const out = String(stdout || "").trim();
            root.spotifyAuthState = (out === "AUTHORIZED") ? "Authorized ✓" : "Not authorized yet";
        }
    }

    RunCommand {
        id: authRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            root.spotifyAuthBusy = false;
            const out = String(stdout || "").trim();
            if (exitCode === 0 && out.indexOf("AUTH_OK") !== -1) {
                root.spotifyAuthState = "Authorized ✓";
            } else {
                const err = String(stderr || "").trim();
                root.spotifyAuthState = err !== "" ? ("Failed: " + err) : "Authorization failed or timed out";
            }
        }
    }

    RunCommand {
        id: karaokeCheckRunner
        onExited: function(cmd, exitCode, exitStatus, stdout, stderr) {
            if (cmd !== root.karaokeCheckCmd) {
                return;
            }
            root.karaokeCheckCmd = "";
            root.karaokeCheckBusy = false;
            try {
                const res = JSON.parse(String(stdout || "").trim());
                if (res.demucs && res.cuda) {
                    root.karaokeCheckState = i18n("Ready ✓ (Demucs + CUDA)");
                } else if (res.demucs) {
                    root.karaokeCheckState = i18n("Demucs available (CPU only — no CUDA)");
                } else if (res.error) {
                    root.karaokeCheckState = i18n("Center cancel only (%1)", String(res.error));
                } else {
                    root.karaokeCheckState = i18n("Center cancel only (no Demucs)");
                }
            } catch (e) {
                const err = String(stderr || stdout || "").trim().split("\n")[0];
                root.karaokeCheckState = err !== ""
                    ? i18n("Check failed: %1", err)
                    : i18n("Check failed (exit %1)", exitCode);
            }
        }
    }

    Kirigami.FormLayout {
        Layout.fillWidth: true

        TextField {
            id: playersField
            Kirigami.FormData.label: i18n("Player priority (comma-separated):")
            placeholderText: i18n("Auto (e.g. spotifast,spotify,firefox)")
            Layout.fillWidth: true
        }

        ComboBox {
            id: profanityCombo
            Kirigami.FormData.label: i18n("Profanity filter:")
            model: [
                { text: i18n("None"), value: "none" },
                { text: i18n("Partial (b*****d)"), value: "partial" },
                { text: i18n("Full (*******)"), value: "full" }
            ]
            textRole: "text"
            valueRole: "value"
            currentIndex: Math.max(0, model.findIndex(item => item.value === root.cfg_profanityFilter))
            onActivated: root.cfg_profanityFilter = currentValue
        }

        SpinBox {
            id: panelWidthSpin
            Kirigami.FormData.label: i18n("Fixed taskbar width (px):")
            from: 160
            to: 900
            stepSize: 20
        }

        SpinBox {
            id: panelFontSizeSpin
            Kirigami.FormData.label: i18n("Taskbar font size (px):")
            from: 10
            to: 24
        }

        ComboBox {
            id: panelTextAlignCombo
            Kirigami.FormData.label: i18n("Taskbar text alignment:")
            model: [
                { text: i18n("Left"), value: "left" },
                { text: i18n("Center"), value: "center" },
                { text: i18n("Right"), value: "right" }
            ]
            textRole: "text"
            valueRole: "value"
            currentIndex: {
                const idx = model.findIndex(item => item.value === root.cfg_panelTextAlign);
                return idx >= 0 ? idx : 1;
            }
            onActivated: root.cfg_panelTextAlign = currentValue
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Taskbar lyric motion:")
            spacing: Kirigami.Units.smallSpacing

            Slider {
                id: panelMotionSlider
                Layout.preferredWidth: Kirigami.Units.gridUnit * 10
                from: 0
                to: 150
                stepSize: 5
                snapMode: Slider.SnapAlways
            }

            Label {
                Layout.minimumWidth: Kirigami.Units.gridUnit * 4
                text: panelMotionSlider.value === 0 ? i18n("Still") : i18n("%1%", Math.round(panelMotionSlider.value))
            }
        }

        SpinBox {
            id: lyricOffsetSpin
            Kirigami.FormData.label: i18n("Default timing offset (ms):")
            from: -10000
            to: 10000
            stepSize: 10
            editable: true
            textFromValue: function(value) {
                return (value > 0 ? "+" : "") + value;
            }
            valueFromText: function(text) {
                const v = parseInt(String(text).replace(/[^0-9+\-−]/g, "").replace("−", "-"), 10);
                return isNaN(v) ? 0 : v;
            }
        }

        Label {
            Layout.maximumWidth: Kirigami.Units.gridUnit * 24
            wrapMode: Text.WordWrap
            text: i18n("Applies to every song. Positive shows lyrics earlier, negative later. For a single song, use the stopwatch button in the popup or the “Timing” button in full screen (or scroll the mouse wheel there): it shows the lyrics flowing live so you can line them up, and remembers the fix for that song.")
            font: Kirigami.Theme.smallFont
            opacity: 0.7
        }

        RowLayout {
            Label {
                text: i18np("%1 song has its own timing", "%1 songs have their own timing", root.savedOffsetCount)
                opacity: 0.8
            }
            Button {
                text: i18n("Forget all")
                icon.name: "edit-clear-history"
                enabled: root.savedOffsetCount > 0
                onClicked: offsetClearRunner.run("python3 " + root.shellQuote(root.storeScriptPath) + " offset-clear # " + Date.now())
            }
        }

        ComboBox {
            Kirigami.FormData.label: i18n("Animation:")
            model: [
                { text: i18n("30 fps (saves the most power)"), value: 30 },
                { text: i18n("60 fps"), value: 60 },
                { text: i18n("Every frame of the screen"), value: 0 }
            ]
            textRole: "text"
            valueRole: "value"
            currentIndex: {
                const idx = model.findIndex(item => item.value === root.cfg_maxFps);
                return idx >= 0 ? idx : 1;
            }
            onActivated: root.cfg_maxFps = currentValue
        }

        CheckBox {
            id: hideWhenIdleCheck
            Kirigami.FormData.label: i18n("Behavior:")
            text: i18n("Hide taskbar widget when no player is active")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Full-Screen (Cinema) Theme")
        }

        ComboBox {
            id: cinemaThemeCombo
            Kirigami.FormData.label: i18n("Theme:")
            model: [
                { text: i18n("Classic (album art + full lyrics)"), value: "classic" },
                { text: i18n("Brat — minimal (current word only)"), value: "minimal" },
                { text: i18n("Chalk — hand-drawn (words act out the song)"), value: "chalk" },
                { text: i18n("Word — typed on an old CRT (typos and grammar check)"), value: "word" }
            ]
            textRole: "text"
            valueRole: "value"
            currentIndex: {
                const idx = model.findIndex(item => item.value === root.cfg_cinemaTheme);
                return idx >= 0 ? idx : 0;
            }
            onActivated: root.cfg_cinemaTheme = currentValue
        }

        Label {
            text: i18n("Themes only change the full-screen window. Brat shows just the current word, centered on lime green in lowercase Calibri with no punctuation, with Previous/Next below it (shown while you move the mouse). Chalk hand-letters the words in pastel chalk on black, in 1-3 colors matched to the album cover, and bends each one into an expression on its beat. Word types the song into a 2003 word processor on a bulging CRT monitor, misspelling and correcting long held words, with red and green underlines for spelling and grammar. You can also switch themes from the full-screen window itself (top-right, when you move the mouse).")
            font: Kirigami.Theme.smallFont
            opacity: 0.7
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Karaoke")
        }

        ComboBox {
            id: karaokeEngineCombo
            Kirigami.FormData.label: i18n("Vocal remover:")
            model: [
                { text: i18n("Automatic (GPU if available)"), value: "auto" },
                { text: i18n("HT-Demucs (AI, needs torch)"), value: "demucs" },
                { text: i18n("HT-Demucs 6-stem: adds guitar & piano (GPU, slower)"), value: "demucs6" },
                { text: i18n("Center cancel (simple, no delay)"), value: "center" }
            ]
            textRole: "text"
            valueRole: "value"
            currentIndex: {
                const idx = model.findIndex(item => item.value === root.cfg_karaokeEngine);
                return idx >= 0 ? idx : 0;
            }
            onActivated: root.cfg_karaokeEngine = currentValue
        }

        TextField {
            id: karaokePythonField
            Kirigami.FormData.label: i18n("Python with torch + demucs:")
            placeholderText: "python3"
            Layout.fillWidth: true
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Setup check:")
            Layout.fillWidth: true
            spacing: 10

            Button {
                text: root.karaokeCheckBusy ? i18n("Checking…") : i18n("Test Karaoke Setup")
                icon.name: "system-run"
                enabled: !root.karaokeCheckBusy
                onClicked: root.testKaraokeSetup()
            }

            Label {
                text: root.karaokeCheckState
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
                opacity: 0.85
            }
        }

        Label {
            text: i18n("The microphone button in the popup and the Karaoke button in full screen (key K) take the vocals out of the song while it plays. HT-Demucs separates them on the GPU and plays the song about a second late; the lyrics follow automatically. Center cancel removes what sounds the same in both speakers: no setup, but rougher. Point the Python field at a virtual environment that has torch and demucs installed (for example ~/venvs/karaoke/bin/python).")
            font: Kirigami.Theme.smallFont
            opacity: 0.7
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Offline Lyrics")
        }

        CheckBox {
            id: saveLyricsCheck
            Kirigami.FormData.label: i18n("Local lyrics:")
            text: i18n("Save lyrics locally for offline playback")
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Lyrics folder:")
            Layout.fillWidth: true
            enabled: saveLyricsCheck.checked
            spacing: 6

            TextField {
                id: lyricsDirField
                Layout.fillWidth: true
                Layout.minimumWidth: Kirigami.Units.gridUnit * 14
                placeholderText: root.defaultLyricsDir
                onEditingFinished: root.refreshLyricsStats()
            }

            Button {
                icon.name: "document-open-folder"
                text: i18n("Browse…")
                onClicked: lyricsDirDialog.open()
            }

            Button {
                icon.name: "folder-open"
                text: i18n("Open Folder")
                onClicked: {
                    if (root.lyricsResolvedDir !== "") {
                        Qt.openUrlExternally("file://" + root.lyricsResolvedDir);
                    } else {
                        root.refreshLyricsStats();
                    }
                }
            }
        }

        Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            font: Kirigami.Theme.smallFont
            opacity: 0.75
            text: {
                const info = root.lyricsStoreInfo !== "" ? root.lyricsStoreInfo + " — " : "";
                return info + i18n("Lyrics are saved as \"Artist - Title.lrc\" (plus exact word timing in .sync/) and are loaded from here first, even with no internet. If a song shows the wrong lyrics, the retry button fetches them from another source and updates the saved copy. You can edit the .lrc files; if one is replaced, your version is kept as .lrc.bak.");
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Spotify Direct (Web API)")
        }

        CheckBox {
            id: spotifyEnabledCheck
            Kirigami.FormData.label: i18n("Spotify Direct:")
            text: i18n("Fetch playback directly from Spotify (falls back to default player when idle)")
        }

        TextField {
            id: spotifyClientIdField
            Kirigami.FormData.label: i18n("Spotify Client ID:")
            placeholderText: i18n("Your Spotify Developer App Client ID")
            Layout.fillWidth: true
            onTextChanged: root.checkSpotifyAuth()
        }

        TextField {
            id: spotifyClientSecretField
            Kirigami.FormData.label: i18n("Client Secret (optional):")
            placeholderText: i18n("Optional — PKCE works with Client ID alone")
            echoMode: TextInput.Password
            Layout.fillWidth: true
        }

        TextField {
            id: spotifyRedirectField
            Kirigami.FormData.label: i18n("Redirect URI:")
            placeholderText: "http://127.0.0.1:8898/login"
            Layout.fillWidth: true
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Authorization:")
            spacing: 10

            Button {
                text: root.spotifyAuthBusy ? i18n("Authorizing…") : i18n("Authorize Spotify")
                enabled: !root.spotifyAuthBusy && spotifyClientIdField.text.trim() !== ""
                onClicked: root.authorizeSpotify()
            }

            Label {
                text: root.spotifyAuthState
                opacity: 0.85
            }
        }
    }
}
