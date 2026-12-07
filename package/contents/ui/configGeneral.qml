import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: root

    property alias cfg_players: playersField.text
    property string cfg_profanityFilter
    property alias cfg_maxPanelWidth: maxPanelWidthSpin.value
    property alias cfg_panelFontSize: panelFontSizeSpin.value
    property alias cfg_showAlbumArtInPanel: showAlbumArtCheck.checked
    property alias cfg_showAmbientGlow: showAmbientGlowCheck.checked
    property alias cfg_hideWhenIdle: hideWhenIdleCheck.checked
    property alias cfg_clickOpensPopup: clickOpensPopupCheck.checked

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
            id: maxPanelWidthSpin
            Kirigami.FormData.label: i18n("Max taskbar width (px):")
            from: 180
            to: 900
            stepSize: 20
        }

        SpinBox {
            id: panelFontSizeSpin
            Kirigami.FormData.label: i18n("Taskbar font size (px):")
            from: 10
            to: 24
        }

        CheckBox {
            id: showAlbumArtCheck
            Kirigami.FormData.label: i18n("Taskbar appearance:")
            text: i18n("Show album art thumbnail")
        }

        CheckBox {
            id: showAmbientGlowCheck
            text: i18n("Show album-tinted ambient pill")
        }

        CheckBox {
            id: hideWhenIdleCheck
            text: i18n("Hide taskbar widget when no player is active")
        }

        CheckBox {
            id: clickOpensPopupCheck
            Kirigami.FormData.label: i18n("Interaction:")
            text: i18n("Left-click opens synced lyrics popup (album art / middle-click toggles play-pause)")
        }
    }
}
