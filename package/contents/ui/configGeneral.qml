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
    }
}
