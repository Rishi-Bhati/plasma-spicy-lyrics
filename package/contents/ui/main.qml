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

    readonly property color effectiveAccent: (backend.coverUrl !== "" && imageColors.highlight && imageColors.highlight.a > 0)
        ? imageColors.highlight
        : "#1ed760"
    readonly property color effectiveDominant: (backend.coverUrl !== "" && imageColors.dominant && imageColors.dominant.a > 0)
        ? imageColors.dominant
        : "#182026"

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
