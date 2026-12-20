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

    readonly property color effectiveAccent: "#ffffff"
    readonly property color effectiveDominant: "#14161b"
    readonly property alias backend: lyricBackend
    property bool cinemaOpen: false
    readonly property string cinemaScreen: cinemaLoader.item ? cinemaLoader.item.screenName : ""

    LyricBackend {
        id: lyricBackend
        players: Plasmoid.configuration.players
        profanityFilter: Plasmoid.configuration.profanityFilter
        globalOffsetMs: Plasmoid.configuration.lyricOffsetMs
        spotifyEnabled: Plasmoid.configuration.spotifyEnabled
        spotifyClientId: Plasmoid.configuration.spotifyClientId
        spotifyClientSecret: Plasmoid.configuration.spotifyClientSecret
        saveLyrics: Plasmoid.configuration.saveLyrics
        lyricsSaveDir: Plasmoid.configuration.lyricsSaveDir
        maxFps: Plasmoid.configuration.maxFps
        karaokePython: Plasmoid.configuration.karaokePython
        karaokeEngine: Plasmoid.configuration.karaokeEngine
        // Each view knows whether anybody can see it
        animationNeeded: main.cinemaOpen
            || Boolean(main.compactRepresentationItem && main.compactRepresentationItem.live)
            || Boolean(main.fullRepresentationItem && main.fullRepresentationItem.live)
    }

    Loader {
        id: cinemaLoader
        active: main.cinemaOpen
        sourceComponent: CinemaWindow {
            backend: main.backend
            mainRoot: main
            cinemaTheme: Plasmoid.configuration.cinemaTheme
            cinemaFontScale: Plasmoid.configuration.cinemaFontScale
            chordsZoom: Plasmoid.configuration.chordsZoom
            onFontScaleChangeRequested: function(scale) {
                Plasmoid.configuration.cinemaFontScale = scale;
            }
            onChordsZoomChangeRequested: function(zoom) {
                Plasmoid.configuration.chordsZoom = zoom;
            }
            // Theme picker in the full-screen window: persist the choice so
            // settings and the window stay in sync (and it survives restarts).
            onThemeChangeRequested: function(theme) {
                Plasmoid.configuration.cinemaTheme = theme;
            }
        }
    }

    compactRepresentation: CompactRepresentation {
        backend: main.backend
        mainRoot: main
        accentColor: main.effectiveAccent
        dominantColor: main.effectiveDominant
    }

    fullRepresentation: FullRepresentation {
        backend: main.backend
        mainRoot: main
        accentColor: main.effectiveAccent
        dominantColor: main.effectiveDominant
    }
}
