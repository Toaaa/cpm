import SwiftUI
import AVFoundation
import AppKit
import CoreMedia

/// NEU (Medien-Überarbeitung – "durch Videos scrubben"): EIN gemeinsamer
/// Videoplayer für alle Kacheln des Medien-Tabs.
///
/// WARUM NUR EINER: Ein eigener `AVPlayer` pro Kachel wäre bei einem Raster
/// mit dutzenden Dateien sofort zu teuer (jeder Player zieht Decoder und
/// Speicher). Es kann aber ohnehin immer nur EINE Kachel gescrubbt werden –
/// die Maus ist ja nur an einer Stelle. Also lädt dieser Controller genau
/// das Video, über dem die Maus gerade steht, und gibt ihn beim Wechsel an
/// die nächste Kachel weiter.
///
/// OHNE TON (so gewünscht): Der Player ist fest stummgeschaltet. Es wird
/// auch kein Audio-Session-Working betrieben – ein Video darf beim
/// Überfahren also niemals Ton abspielen.
///
/// Gesucht wird über `seek` mit einer Toleranz von einem Frame: Eine
/// Toleranz von NULL würde für jeden Mauspixel eine exakte Dekodierung
/// erzwingen und beim Ziehen sichtbar ruckeln. Ein Frame Toleranz ist
/// optisch nicht zu unterscheiden, erlaubt dem Decoder aber die schnellen
/// Pfade.
@MainActor
@Observable
final class VideoScrubController {

    /// Der aktuelle Player. Kein beobachteter Zustand – er wechselt nie,
    /// er wird nur weitergereicht (siehe `VideoPlayerLayerView`).
    @ObservationIgnored private let player = AVPlayer()

    /// Das Video, das gerade geladen ist. `nil` = noch keines.
    ///
    /// Wird beim Verlassen NICHT zurückgesetzt: Wer dieselbe Kachel erneut
    /// überfährt, sieht sein Bild sofort wieder – ohne erneutes Laden.
    private(set) var activeID: UUID?

    /// Erst `true`, wenn das aktuelle Video tatsächlich abspielbereit ist.
    /// Bis dahin zeigt die Kachel ihr Standbild.
    private(set) var isReady = false

    private(set) var duration: TimeInterval = 0

    /// Position, die im Zeit-Etikett angezeigt wird (an der Mausposition,
    /// nicht an der Abspielposition – es wird ja nicht abgespielt).
    private(set) var currentSeconds: TimeInterval = 0

    /// Anteil 0…1 der aktuellen Scrub-Position – treibt den Fortschritt der
    /// Scrub-Leiste. Liegt hier und nicht in der Kachel, damit beim Ziehen
    /// nur die kleine Leiste neu gezeichnet wird und nicht die ganze Kachel
    /// (siehe `MediaFileTileView`).
    private(set) var fraction: Double = 0

    /// Zuletzt angesprungene Stelle – siehe `scrub(toFraction:)`.
    @ObservationIgnored private var lastSeekFraction: Double = -1
    @ObservationIgnored private var readinessTask: Task<Void, Never>?
    /// NEU (Bugfix „<<<< FigFile >>>> signalled err=-12203"): Der für das
    /// gerade geladene Video offen gehaltene Security-Scope des Media
    /// Ordners – siehe `beginSecurityScope()`.
    @ObservationIgnored private var grantedScopeURL: URL?

    init() {
        player.isMuted = true
        player.volume = 0
        // Kein Puffern "für flüssige Wiedergabe" – es wird nie abgespielt,
        // nur gesucht. Das spart Wartezeit beim ersten Bild.
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
    }

    /// Der Player für die Anzeige-Ebene (siehe `VideoPlayerLayerView`).
    var avPlayer: AVPlayer { player }

    /// Lädt `url`, falls nicht schon genau dieses Video geladen ist.
    func begin(id: UUID, url: URL) {
        guard activeID != id else { return }

        // NEU (Bugfix „<<<< FigFile >>>> signalled err=-12203", gemeldet
        // beim Überfahren der Medien-Kacheln): Der Media Ordner liegt
        // AUSSERHALB der Sandbox. Ohne den Security-Scope seines Bookmarks
        // kann AVFoundation die Datei nicht öffnen – der Player meldete
        // endlos `FigFile … err=-12203`, `load(.duration)` schlug fehl, und
        // damit blieb `isReady` für immer `false`. Genau daher kam der
        // leere Kasten beim Überfahren eines Videos und der fehlende
        // Scrub. Der Scope wird hier für die GESAMTE Lebensdauer des
        // geladenen Videos offen gehalten, weil der Player die Datei beim
        // Suchen (und beim Nachdekodieren) immer wieder lesen muss – ein
        // kurzes Öffnen/Schließen um den Aufruf herum würde nicht reichen.
        // Geschlossen wird er erst, wenn ein ANDERES Video geladen wird
        // oder der Tab verlassen wird (`tearDown()`).
        beginSecurityScope()

        activeID = id
        isReady = false
        duration = 0
        currentSeconds = 0
        fraction = 0
        lastSeekFraction = -1

        readinessTask?.cancel()
        player.pause()

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)

        readinessTask = Task { @MainActor [weak self] in
            // Auf die Dauer warten: Sie liefert gleichzeitig die
            // Bereitschaft, ohne dass ein KVO-Beobachter nötig wäre.
            guard let loadedDuration = try? await item.asset.load(.duration) else { return }
            guard let self, !Task.isCancelled, self.activeID == id else { return }

            self.duration = loadedDuration.isNumeric ? loadedDuration.seconds : 0
            self.fraction = 0
            self.currentSeconds = 0
            // Startbild setzen, damit die Kachel sofort etwas zeigt.
            // WICHTIG: die Fassung MIT `completionHandler` – die kurze
            // Variante würde in einem `async`-Kontext auf die
            // `async`-Überladung von `seek` auflösen, die hier nichts zu
            // suchen hat (der Aufruf ist eine reine Zustandsänderung).
            self.player.seek(
                to: .zero,
                toleranceBefore: .zero,
                toleranceAfter: .zero,
                completionHandler: { _ in }
            )
            self.isReady = true
        }
    }

    /// Springt an die Stelle `fraction` (0…1) des Videos.
    func scrub(toFraction rawFraction: Double) {
        guard isReady, duration > 0 else { return }

        let clamped = min(max(rawFraction, 0), 1)

        // Nur wirklich springen, wenn sich sichtbar etwas ändert (0,2 %).
        // Sonst würde jede kleinste Mauszuckung eine weitere Suche in die
        // Warteschlange des Players stellen, obwohl sie dasselbe Bild
        // ergeben würde.
        guard abs(clamped - lastSeekFraction) > 0.002 else { return }
        lastSeekFraction = clamped

        fraction = clamped
        currentSeconds = clamped * duration

        let timescale: CMTimeScale = 600
        let target = CMTime(seconds: clamped * duration, preferredTimescale: timescale)
        // Ein Frame Toleranz (bei 30 fps rund 0,033 s) – siehe Typ-Kommentar.
        let tolerance = CMTime(seconds: 1.0 / 30.0, preferredTimescale: timescale)

        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    /// Maus hat die Kachel verlassen: anhalten, aber das Video geladen
    /// lassen (siehe `activeID`).
    func pauseScrubbing() {
        player.pause()
    }

    /// NEU: Video entladen UND den Security-Scope schließen. Wird beim
    /// Verlassen des Medien-Tabs gerufen – solange der Tab offen ist, bleibt
    /// eine einmal geladene Datei bewusst greifbar (siehe `activeID`), damit
    /// ein erneutes Überfahren sofort ein Bild zeigt statt neu zu laden.
    func tearDown() {
        readinessTask?.cancel()
        readinessTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)

        activeID = nil
        isReady = false
        duration = 0
        currentSeconds = 0
        fraction = 0
        lastSeekFraction = -1

        endSecurityScope()
    }

    // MARK: - Security-Scope

    /// Öffnet den Security-Scope des Media Ordners (genau einmal).
    private func beginSecurityScope() {
        endSecurityScope()
        guard let mediaFolderURL = BookmarkService.shared.mediaFolderURL,
              mediaFolderURL.startAccessingSecurityScopedResource() else { return }
        grantedScopeURL = mediaFolderURL
    }

    /// Schließt den Scope wieder – ABER NUR, wenn `beginSecurityScope()` ihn
    /// auch tatsächlich bekommen hat. Ein unpaariges `stop` würde den Zugriff
    /// für alle anderen Stellen im Programm mit abräumen.
    private func endSecurityScope() {
        grantedScopeURL?.stopAccessingSecurityScopedResource()
        grantedScopeURL = nil
    }
}

// MARK: - Die Anzeige-Ebene

/// NEU: Zeigt das Bild des gemeinsamen Players in einer SwiftUI-Ansicht.
///
/// `AVPlayerLayer` ist die einzige Möglichkeit, ein Video ohne eigene
/// Wiedergabesteuerung direkt in eine Ansicht zu legen.
///
/// WICHTIG (Ebene): Eine `NSViewRepresentable` bringt eine ECHTE AppKit-View
/// mit – die liegt immer ÜBER dem, was SwiftUI im selben Bereich zeichnet.
/// Deshalb liegt auf der Kachel bewusst KEIN SwiftUI-Element über dem
/// Videobild (das Standbild wird stattdessen ausgeblendet, und die
/// Scrub-Anzeige sitzt UNTER dem Bild, siehe `MediaFileTileView`). Anders
/// wäre sie vom Videobild verdeckt.
struct VideoPlayerLayerView: NSViewRepresentable {

    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.attach(player: player)
        return view
    }

    func updateNSView(_ nsView: PlayerHostView, context: Context) {
        nsView.attach(player: player)
    }

    final class PlayerHostView: NSView {

        private let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            // Reihenfolge ist wichtig: `wantsLayer` zuerst, DANN die Ebene
            // setzen – sonst legt AppKit eine eigene Standardebene an und
            // die Player-Ebene bliebe ungenutzt.
            wantsLayer = true
            layer = playerLayer
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = NSColor.black.cgColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) wird nicht verwendet") }

        func attach(player: AVPlayer) {
            if playerLayer.player !== player {
                playerLayer.player = player
            }
        }

        /// WICHTIG: Diese Ansicht ist eine reine Anzeigefläche. Ohne diese
        /// Überschreibung würde die AppKit-Ebene die Mausereignisse
        /// annehmen und damit das Hover-/Scrub-Tracking der Kachel
        /// abwürgen (und Doppelklick/Drag gingen verloren) – exakt
        /// dasselbe Vorgehen wie bei `AssetInfoWindowProbe` und
        /// `PassthroughView`.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
