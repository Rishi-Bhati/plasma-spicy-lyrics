import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: root

    property alias cfg_players: playersField.text
    property string cfg_profanityFilter
    property alias cfg_panelWidth: panelWidthSpin.value
    property alias cfg_panelFontSize: panelFontSizeSpin.value
    property alias cfg_hideWhenIdle: hideWhenIdleCheck.checked
    property alias cfg_lyricOffsetMs: lyricOffsetSpin.value
    property alias cfg_spotifyEnabled: spotifyEnabledCheck.checked
    property alias cfg_spotifyClientId: spotifyClientIdField.text
    property alias cfg_spotifyClientSecret: spotifyClientSecretField.text
    property alias cfg_spotifyRedirectUri: spotifyRedirectField.text

    property string spotifyAuthState: ""
    property bool spotifyAuthBusy: false
    readonly property string spotifyScriptPath: Qt.resolvedUrl("tools/spotifyDirect.py").toString().replace(/^file:\/\//, "")

    function shellQuote(value) {
        return "'" + String(value).replace(/'/g, "'\\''") + "'";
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

    Component.onCompleted: checkSpotifyAuth()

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

        SpinBox {
            id: lyricOffsetSpin
            Kirigami.FormData.label: i18n("Lyrics timing offset (ms):")
            from: -1000
            to: 1000
            stepSize: 20
        }

        Label {
            text: i18n("Positive values show lyrics earlier, negative values later.")
            font: Kirigami.Theme.smallFont
            opacity: 0.7
        }

        CheckBox {
            id: hideWhenIdleCheck
            Kirigami.FormData.label: i18n("Behavior:")
            text: i18n("Hide taskbar widget when no player is active")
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
