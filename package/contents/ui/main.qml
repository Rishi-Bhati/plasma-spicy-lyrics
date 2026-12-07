import QtQuick
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

PlasmoidItem {
    id: main

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: (Plasmoid.configuration.hideWhenIdle && !backend.hasTrack)
        ? PlasmaCore.Types.PassiveStatus
        : PlasmaCore.Types.ActiveStatus

    toolTipMainText: backend.hasTrack
        ? (backend.title !== "" ? backend.title : "Spicy Lyrics")
        : i18n("Spicy Lyrics")
    toolTipSubText: {
        if (!backend.hasTrack) {
            return i18n("Waiting for music playback");
        }
        let sub = backend.artistsDisplay;
        if (backend.activeLineIndex >= 0 && backend.activeLineIndex < backend.lines.length) {
            const cur = backend.lines[backend.activeLineIndex].text;
            if (cur) {
                sub += "\n\n" + cur;
            }
            if (backend.activeLineIndex + 1 < backend.lines.length) {
                sub += "\n" + backend.lines[backend.activeLineIndex + 1].text;
            }
        }
        return sub;
    }

    function boostVibrantAccent(c) {
        if (!c || c.a <= 0) {
            return "#22e58b";
        }
        // Monochrome / dark album covers (e.g. Cigarettes After Sex) get a vivid default accent
        if (c.hslSaturation < 0.28) {
            return "#22e58b";
        }
        const sat = Math.max(0.80, Math.min(1.0, c.hslSaturation * 1.25));
        const light = Math.max(0.58, Math.min(0.68, c.hslLightness));
        return Qt.hsla(c.hslHue, sat, light, 1.0);
    }

    Image {
        id: colorProbeImage
        visible: false
        source: backend.coverUrl
        asynchronous: true
    }

    Kirigami.ImageColors {
        id: imageColors
        source: backend.coverUrl !== "" ? colorProbeImage : null
    }

    readonly property color effectiveAccent: (backend.coverUrl !== "" && imageColors.highlight)
        ? boostVibrantAccent(imageColors.highlight)
        : "#22e58b"
    readonly property color effectiveDominant: (backend.coverUrl !== "" && imageColors.dominant && imageColors.dominant.a > 0)
        ? imageColors.dominant
        : "#141920"

    readonly property alias backend: lyricBackend

    LyricBackend {
        id: lyricBackend
        players: Plasmoid.configuration.players
        profanityFilter: Plasmoid.configuration.profanityFilter
        animationNeeded: main.expanded || !Plasmoid.configuration.hideWhenIdle || lyricBackend.hasTrack
    }

    compactRepresentation: CompactRepresentation {
        backend: main.backend
        mainRoot: main
        accentColor: main.effectiveAccent
        dominantColor: main.effectiveDominant
    }

    fullRepresentation: FullRepresentation {
        backend: main.backend
        accentColor: main.effectiveAccent
        dominantColor: main.effectiveDominant
    }
}
