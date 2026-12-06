import SwiftUI
import AppKit

/// NEU (Medien-Überarbeitung): Meldet Hover-Zustand UND Mausposition einer
/// Kachel – die Grundlage für das Scrubben durch Videos.
///
/// WARUM NICHT `.onHover` / `.onContinuousHover`: Beide setzen intern auf
/// Tracking-Areas mit festem Rechteck auf und bleiben in scrollenden
/// Containern bekanntermaßen "hängen" – scrollt eine Kachel unter einem
/// unbewegten Mauszeiger weg, kommt kein `mouseExited` mehr an, und die
/// Kachel bleibt optisch überfahren stehen. Für die Medien-Kacheln wäre das
/// besonders unangenehm: Ein hängengebliebenes Hover würde das Scrubben
/// eines Videos fortsetzen, über dem die Maus gar nicht mehr steht.
///
/// Deshalb dieselbe Lösung wie in `HoverTrackingModifier`, nur zusätzlich
/// um die POSITION erweitert:
///   * `.inVisibleRect` lässt AppKit die Fläche beim Scrollen automatisch
///     mitführen.
///   * Bei jedem `updateTrackingAreas()` (also bei jedem Scroll- und
///     Layout-Wechsel) wird zusätzlich die tatsächliche Mausposition gegen
///     die sichtbare Fläche geprüft und der Zustand bei Bedarf korrigiert –
///     unabhängig davon, ob AppKit ein Exit-Event erzeugt.
///
/// WICHTIG: Die Fläche wird nur EINMAL angelegt und nie wieder entfernt –
/// siehe die ausführliche Begründung in `updateTrackingAreas()` unten. Ein
/// Entfernen und Neu-Anlegen bei jedem Aufruf (so war es zuvor) erzeugt ein
/// künstliches `mouseExited`/`mouseEntered`-Paar und katapultiert sich mit
/// der Hover-Animation gegenseitig aufschaukelnd in eine Schleife.
///
/// `hitTest` gibt grundsätzlich `nil` zurück: Die Fläche dient nur dem
/// Abhören der Maus, Klicks müssen bei den darunterliegenden
/// SwiftUI-Gesten (Doppelklick, Ziehen, Kontextmenü) ankommen.
struct PointerTrackingArea: NSViewRepresentable {

    /// (Position in lokalen Koordinaten, Größe der Fläche, wird überfahren)
    let onChange: (CGPoint, CGSize, Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onChange = onChange
    }

    final class TrackingView: NSView {

        var onChange: ((CGPoint, CGSize, Bool) -> Void)?

        private var trackingArea: NSTrackingArea?
        private var isCurrentlyHovered = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // `.mouseMoved` aus der Tracking-Area heraus wird nur dann
            // zugestellt, wenn das FENSTER Mausbewegungen überhaupt
            // annimmt. Ohne diese Zeile käme nur "betreten/verlassen" an –
            // das Scrubben würde dann nur beim Hineinfahren einmal
            // springen statt der Maus zu folgen.
            //
            // Bewusst OHNE Rückstellung beim Verlassen: Bei einem Raster
            // mit dutzenden Kacheln würde sich jeder Speichern-/Wiederher-
            // stellen-Vorgang gegenseitig überschreiben (jede Kachel
            // „merkt“ sich den Wert der vorigen). Das Flag kostet nichts,
            // solange niemand auf die Bewegungsereignisse hört.
            if let window, !window.acceptsMouseMovedEvents {
                window.acceptsMouseMovedEvents = true
            }

            // Verlässt die Kachel das Fenster (z.B. weil sie aus dem Raster
            // gescrollt und wiederverwendet wird), wird die gemerkte Fläche
            // verworfen: Eine `NSTrackingArea` lebt nur innerhalb ihres
            // Fensters. Die nächste `updateTrackingAreas()` legt sie dann
            // frisch an (siehe dort).
            if window == nil {
                trackingArea = nil
                isCurrentlyHovered = false
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()

            // ==== BUGFIX (Hover flackerte mit Bildwiederholrate) ====
            // Die Fläche wird EINMAL angelegt und danach NICHT mehr entfernt
            // und neu angelegt.
            //
            // Vorher stand hier bei JEDEM Aufruf ein
            // `removeTrackingArea(...)` mit anschließendem
            // `addTrackingArea(...)`. Das war eine geschlossene Schleife:
            //   1. Maus betritt die Kachel -> „überfahren“ -> die Kachel
            //      skaliert (Hover-Animation).
            //   2. Jeder Schritt dieser Animation ändert die Geometrie ->
            //      AppKit ruft `updateTrackingAreas()` auf – und zwar
            //      während der gesamten Animation, also bis zu 60-mal pro
            //      Sekunde.
            //   3. Eine gerade überfahrene Fläche zu ENTFERNEN und sofort
            //      wieder hinzuzufügen, erzeugt ein `mouseExited` und direkt
            //      danach ein `mouseEntered` (AppKit meldet das Verlassen
            //      einer Fläche auch dann, wenn sie nicht verlassen, sondern
            //      weggenommen wird).
            //   4. Das `mouseExited` schaltet „überfahren“ wieder aus -> die
            //      Animation läuft zurück -> wieder Schritt 2.
            // Ergebnis: Der Hover-Zustand kippte mit der Bildrate hin und
            // her, und weil die Kachel dabei pausenlos neu aufgebaut wurde,
            // ging auch der Mausklick unter.
            //
            // `.inVisibleRect` braucht dieses Nachführen ohnehin nicht:
            // AppKit hält das Rechteck einer solchen Fläche selbst aktuell
            // (genau dafür ist die Option da – deshalb ist hier bewusst KEIN
            // festes `rect: bounds` nötig, das man nachführen müsste).
            if trackingArea == nil {
                // `.mouseMoved` ist hier der entscheidende Zusatz gegenüber
                // `HoverTrackingModifier` – ohne ihn käme nur „betreten/
                // verlassen“, nicht aber die Bewegung dazwischen.
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                    owner: self,
                    userInfo: nil
                )
                addTrackingArea(area)
                trackingArea = area
            }

            // KORREKTUR – NUR ABWÄRTS: Hier wird ausschließlich "nicht mehr
            // überfahren" gemeldet, niemals "überfahren".
            //
            // GRUND (Bugfix "beim Überfahren EINER Kachel leuchten ALLE
            // auf"): Während des Layouts – besonders direkt nach einem
            // Import, wenn viele Kacheln gleichzeitig entstehen – kann die
            // sichtbare Fläche einer Kachel kurz falsch sein (zu groß oder
            // deckungsgleich mit den Nachbarkacheln). Eine Korrektur, die
            // DARAUS ein "überfahren" ableitet, setzt dann bei sämtlichen
            // Kacheln den Hover-Zustand – und kein echtes Mausereignis
            // nimmt ihn je wieder zurück.
            //
            // Der echte Hover kommt deshalb AUSSCHLIESSLICH aus
            // `mouseEntered`/`mouseMoved`/`mouseExited`, also aus echten
            // Mausereignissen des Systems. Diese Prüfung dient nur noch
            // dazu, einen beim Scrollen hängen gebliebenen Zustand
            // aufzuräumen.
            guard isCurrentlyHovered, let window else { return }
            let mouseInWindow = window.mouseLocationOutsideOfEventStream
            let mouseInView = convert(mouseInWindow, from: nil)
            // Kleine Toleranz nach außen: Die Kachel skaliert beim Überfahren
            // minimal, und während dieser Animation kann der umgerechnete
            // Mauspunkt um ein bis zwei Punkt neben der wahren Lage liegen.
            // Ohne diese Reserve würde die Aufräum-Prüfung den Hover mitten
            // in der Animation abräumen – und ihn danach (mangels echtem
            // Mausereignis) nicht wieder herstellen.
            let tolerance = Self.geometryTolerance
            guard !visibleRect.insetBy(dx: -tolerance, dy: -tolerance).contains(mouseInView) else { return }

            isCurrentlyHovered = false
            let size = bounds.size
            // Zustandsänderung NICHT direkt hier: `updateTrackingAreas()`
            // läuft mitten im Layout, ein SwiftUI-`@State`-Schreiben würde
            // dort eine Warnung und einen zusätzlichen Layout-Durchlauf
            // auslösen (siehe HoverTrackingModifier).
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(.zero, size, false)
            }
        }

        /// Reserve in Punkten für die Aufräum-Prüfung oben – siehe dort.
        private static let geometryTolerance: CGFloat = 6

        // ==== GEÄNDERT (Teil desselben Bugfixes) ====
        // Diese drei Rückrufe melden jetzt SOFORT statt über
        // `DispatchQueue.main.async`.
        //
        // Sie kommen aus der normalen Ereignisbearbeitung – nicht, wie die
        // Aufräum-Prüfung oben, mitten aus einem Layout-Durchlauf. Ein
        // Schreiben von SwiftUI-Zustand ist hier also unbedenklich. Die
        // vorherige Verzögerung um einen Durchlauf ließ Ereignis und
        // Zustand auseinanderlaufen: Ein `mouseExited` (sofort gemeldet)
        // und ein `mouseEntered` (verzögert) konnten in beliebiger
        // Reihenfolge beim Zustand ankommen – und sich so gegenseitig
        // überschreiben. Das war der zweite Teil des Flackerns.
        override func mouseEntered(with event: NSEvent) {
            isCurrentlyHovered = true
            report(event)
        }

        override func mouseExited(with event: NSEvent) {
            isCurrentlyHovered = false
            onChange?(.zero, bounds.size, false)
        }

        override func mouseMoved(with event: NSEvent) {
            isCurrentlyHovered = true
            report(event)
        }

        private func report(_ event: NSEvent) {
            onChange?(convert(event.locationInWindow, from: nil), bounds.size, true)
        }

        /// Reine Abhör-Fläche – siehe Typ-Kommentar.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
