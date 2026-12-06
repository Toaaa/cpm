import SwiftUI

/// NEU (Bibliothek-Feature, Phase 11): Rein darstellende, zustandslose
/// Waveform-Ansicht für einen Track in `SoundFileRowView`. Zeichnet die
/// gecachten `peaks` (siehe `SoundFile.waveformPeaks`/`WaveformGenerator`)
/// als vertikale Balken über `Canvas` – bei ~200 Balken pro Zeile deutlich
/// performanter als 200 einzelne SwiftUI-`Rectangle`-Views, gerade wenn
/// mehrere Zeilen gleichzeitig sichtbar sind (Musik-/Soundeffekt-Liste).
///
/// Kennt weder `SoundFile` noch `AudioPlaybackService` – bekommt alles,
/// was sie zum Zeichnen braucht, rein über Parameter hereingereicht
/// (`peaks`, `progress`) und meldet einen Klick nur als reinen
/// Bruchteil `[0...1]` nach außen (`onSeek`). Die eigentliche
/// Interpretation ("was heißt das in Sekunden, welcher Track ist das")
/// bleibt bewusst Sache von `SoundFileRowView`.
struct WaveformView: View {
    /// Normalisierte Peak-Werte im Bereich `[0...1]`. Leer, solange die
    /// Waveform noch nicht berechnet wurde (siehe
    /// `MediaLibraryManager.regenerateWaveformIfNeeded`) – in dem Fall
    /// wird eine flache Platzhalterlinie gezeichnet statt gar nichts.
    let peaks: [Float]

    /// Abspielfortschritt als Bruchteil `[0...1]` des bereits gespielten
    /// Teils. `0`, solange dieser Track nicht der aktuell geladene ist
    /// (siehe `SoundFileRowView.isCurrentlyPlaying`).
    let progress: Double

    /// Wird bei einem Klick auf die Waveform mit der X-Position als
    /// Bruchteil `[0...1]` der Gesamtbreite aufgerufen. Die Umrechnung in
    /// eine Sekundenposition (abhängig von `SoundFile.duration`) macht
    /// der Aufrufer.
    let onSeek: (Double) -> Void

    /// NEU (Design-Überarbeitung): Ob GENAU dieser Track gerade abgespielt
    /// wird (nicht nur geladen/pausiert) – steuert den blauen Glow-Effekt
    /// unten. Bewusst als eigener, expliziter Parameter statt ihn aus
    /// `progress > 0` abzuleiten, weil `progress` auch bei einem
    /// pausierten Track > 0 sein kann (Playhead bleibt an seiner Position
    /// stehen) – der Glow soll aber ausschließlich bei TATSÄCHLICHER
    /// Wiedergabe leuchten.
    var isPlaying: Bool = false

    /// NEU (Waveform-Restart-Zone): Breite des Bereichs ganz links in der
    /// Waveform (in Punkten), der beim Klick NICHT proportional an die
    /// geklickte Stelle springt, sondern den Track immer exakt von vorne
    /// (Sekunde 0) startet – unabhängig davon, wo genau innerhalb dieser
    /// Zone geklickt wurde. Hilfreich, weil ein Klick ganz links sonst
    /// leicht ein paar Millisekunden/Sekunden NACH dem eigentlichen
    /// Anfang landet, je nachdem wie präzise geklickt wird.
    private let restartZoneWidth: CGFloat = 20

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard !peaks.isEmpty else {
                    // Platzhalter: dünne, mittige Linie, solange keine
                    // Peaks vorliegen (z.B. direkt nach dem Import, bevor
                    // WaveformGenerator fertig ist).
                    let midY = size.height / 2
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: midY))
                    path.addLine(to: CGPoint(x: size.width, y: midY))
                    context.stroke(path, with: .color(.secondary.opacity(0.3)), lineWidth: 1)
                    return
                }

                let barWidth = size.width / CGFloat(peaks.count)
                for (index, peak) in peaks.enumerated() {
                    let x = CGFloat(index) * barWidth
                    let barHeight = max(2, CGFloat(peak) * size.height)
                    let rect = CGRect(
                        x: x,
                        y: (size.height - barHeight) / 2,
                        width: max(1, barWidth * 0.7),
                        height: barHeight
                    )
                    let barFraction = Double(index) / Double(peaks.count)
                    let isPlayed = barFraction <= progress
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 1),
                        with: .color(isPlayed ? Color.accentColor : Color.secondary.opacity(0.4))
                    )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard geo.size.width > 0 else { return }
                // NEU (Waveform-Restart-Zone): Klick innerhalb der ersten
                // `restartZoneWidth` Punkte links -> immer exakt von vorne
                // starten (Fraction 0), statt proportional zur Klickposition
                // zu seeken.
                if location.x <= restartZoneWidth {
                    onSeek(0)
                    return
                }
                let fraction = min(max(0, location.x / geo.size.width), 1)
                onSeek(fraction)
            }
        }
        // NEU (Design-Überarbeitung): Leichter blauer Glow um die gesamte
        // Waveform, solange der Track läuft – `.compositingGroup()` sorgt
        // dafür, dass der Schatten auf das GESAMTBILD aller Balken fällt
        // (ein zusammenhängendes Leuchten) statt auf jeden einzelnen
        // Balken separat (was bei ~200 Balken unschön "körnig" aussehen
        // würde). Zwei gestapelte Schatten – ein enger, kräftigerer und
        // ein weiter, weicherer – ergeben ein realistischeres Glühen als
        // ein einzelner `.shadow(...)`-Aufruf.
        .compositingGroup()
        .shadow(color: isPlaying ? Color.accentColor.opacity(0.55) : .clear, radius: isPlaying ? 4 : 0)
        .shadow(color: isPlaying ? Color.accentColor.opacity(0.35) : .clear, radius: isPlaying ? 10 : 0)
        .animation(.easeInOut(duration: 0.35), value: isPlaying)
    }
}
