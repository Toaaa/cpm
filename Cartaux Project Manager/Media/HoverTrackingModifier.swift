import SwiftUI
import AppKit

/// NEU (Design-Überarbeitung, Bugfix): Ersatz für SwiftUIs eingebautes
/// `.onHover(...)`, das innerhalb einer scrollenden Liste (`List`/
/// `ScrollView`) bekanntermaßen "hängen bleiben" kann: Scrollt eine Zeile
/// unter einem UNBEWEGTEN Mauszeiger weg, feuert SwiftUI dabei oft kein
/// `mouseExited` mehr (die zugrundeliegende Tracking-Area wird beim
/// reinen Scrollen nicht neu ausgewertet) – die Zeile bleibt optisch
/// "gehovert" stehen, obwohl die Maus längst über einer anderen Zeile
/// steht (dasselbe Symptom trat bereits bei `AssetItemView` in
/// `ProjectDetailView` auf).
///
/// Lösung: eine eigene, unsichtbare `NSView` mit einer `NSTrackingArea`,
/// die explizit mit der Option `.inVisibleRect` erzeugt wird – AppKit
/// aktualisiert `.inVisibleRect`-Tracking-Areas automatisch bei jedem
/// Scroll-/Layout-Wechsel (anders als eine "normale" Tracking-Area mit
/// festem `rect`), wodurch `mouseEntered`/`mouseExited` auch beim
/// Wegscrollen zuverlässig feuern.
private struct HoverTrackingArea: NSViewRepresentable {
    let onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let view = TrackingNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        // Closure bei jedem Re-Render aktualisieren (z.B. wenn `file` sich
        // ändert), damit die NSView nie eine veraltete Closure über einen
        // längst nicht mehr existierenden State-Wert hält.
        nsView.onHoverChange = onHoverChange
    }

    final class TrackingNSView: NSView {
        var onHoverChange: ((Bool) -> Void)?
        private var trackingArea: NSTrackingArea?
        // NEU (Bugfix, hängenbleibendes Hover beim Scrollen): Zusätzlicher,
        // manuell nachgeführter Hover-Zustand – siehe Kommentar unten in
        // `updateTrackingAreas()` für den Grund.
        private var isCurrentlyHovered = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // inVisibleRect follows scrolling/resizing without replacement.
            if trackingArea == nil {
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                    owner: self,
                    userInfo: nil
                )
                addTrackingArea(area)
                trackingArea = area
            }

            // NEU (Bugfix, hängenbleibendes Hover beim Scrollen): AppKit
            // ruft `updateTrackingAreas()` beim Scrollen zwar zuverlässig
            // auf (deshalb landen wir überhaupt hier) und berechnet die
            // `.inVisibleRect`-Tracking-Area korrekt neu – synthetisiert
            // daraus aber NUR dann ein tatsächliches `mouseExited`-Event,
            // wenn zusätzlich ein ECHTES Maus-Event eintrifft. Bleibt die
            // Maus beim Scrollen unbewegt (der genau hier gemeldete Bug),
            // bleibt dieses `mouseExited` schlicht aus – ein seit Jahren
            // bekanntes AppKit-Verhalten bei `.inVisibleRect` in
            // scrollenden Containern, nicht spezifisch für diese App.
            //
            // Deshalb hier zusätzlich, unabhängig von echten Maus-Events,
            // die AKTUELLE Mausposition (ohne auf ein Event angewiesen zu
            // sein: `mouseLocationOutsideOfEventStream`) in
            // View-Koordinaten umrechnen und mit der sichtbaren Fläche
            // (`visibleRect`, berücksichtigt auch teilweise verdeckte/
            // weggescrollte Zeilen) abgleichen. Weicht das Ergebnis vom
            // zuletzt gemeldeten Zustand ab, wird der Callback manuell
            // ausgelöst – so wird der Hover-Zustand bei jedem Scroll
            // (der ja immer `updateTrackingAreas()` auslöst) korrigiert,
            // ganz ohne auf ein von AppKit synthetisiertes Exit-Event zu
            // warten.
            guard let window else { return }
            let mouseLocationInWindow = window.mouseLocationOutsideOfEventStream
            let mouseLocationInView = convert(mouseLocationInWindow, from: nil)
            let isHoveredNow = visibleRect.contains(mouseLocationInView)
            if isHoveredNow != isCurrentlyHovered {
                isCurrentlyHovered = isHoveredNow
                // BUGFIX (Zustandsänderung während des Layouts):
                // `updateTrackingAreas()` wird von AppKit MITTEN im
                // Layout-Durchlauf aufgerufen. Der Callback schreibt in den
                // Aufrufern SwiftUI-`@State` (`isHovering`, siehe
                // ProjectListView/ActiveProjectsView/SidebarView) – das
                // direkt während des Layouts zu tun führt zu
                // "Modifying state during view update"-Warnungen und einem
                // zusätzlichen Layout-Pass (sichtbar als Ruckeln beim
                // Scrollen). Deshalb auf den nächsten Runloop-Tick
                // verschieben.
                let newHovered = isHoveredNow
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isCurrentlyHovered == newHovered else { return }
                    self.onHoverChange?(newHovered)
                }
            }
        }

        override func mouseEntered(with event: NSEvent) {
            isCurrentlyHovered = true
            onHoverChange?(true)
        }

        override func mouseExited(with event: NSEvent) {
            isCurrentlyHovered = false
            onHoverChange?(false)
        }
    }
}

extension View {
    /// Drop-in-Ersatz für `.onHover { hovering in ... }` (identische
    /// Closure-Signatur) – siehe `HoverTrackingArea` oben für den Grund,
    /// warum das normale `.onHover` in scrollenden Listen nicht reicht.
    /// Als unsichtbarer `.background(...)` eingehängt, damit die Tracking-
    /// View exakt dieselbe Größe wie der Empfänger annimmt, ohne dessen
    /// Layout zu beeinflussen.
    func scrollSafeHover(perform action: @escaping (Bool) -> Void) -> some View {
        background(HoverTrackingArea(onHoverChange: action))
    }
}
