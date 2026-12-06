import SwiftUI

/// NEU (Design-Überarbeitung, Bibliothek-Badges): Zentrale Farblogik für die
/// kleinen Metadaten-Badges (Genre/Stimmung/Tonart/BPM) in
/// `SoundFileRowView` und `MediaFileRowView` – vorher hatten alle Badges
/// dieselbe neutrale `.secondary`-Farbe, jetzt bekommt jede Kategorie eine
/// eigene, klar unterscheidbare Farbcodierung:
///
/// - Genre: IMMER Blau.
/// - Stimmung: IMMER Grün.
/// - Tonart ("Key"): jeder Tonart-String bekommt eine eigene, aber STABILE
///   Farbe entlang des Farbspektrums (siehe `keyColor(for:)`).
/// - BPM: eine Verlaufsfarbe von Rot (60 BPM und langsamer) über Gelb/Grün
///   bis Grün (160 BPM und schneller), siehe `bpmColor(for:)`.
///
/// Bewusst ein reiner, zustandsloser Namespace (`enum` ohne Cases, analog
/// zu `WaveformGenerator`) statt einer Instanzmethode pro View – beide
/// Row-Views greifen identisch darauf zu, ohne die Logik zu duplizieren.
enum LibraryBadgeStyling {

    /// Genre-Badges sind immer Blau.
    static let genreColor: Color = .blue

    /// Stimmung-Badges sind immer Grün.
    static let moodColor: Color = .green

    /// NEU (Medien-Überarbeitung, 2026-10-02): Jedes Ablagefach im Medien-Tab
    /// bekommt eine eigene, STABILE Farbe – man erkennt die Fächer im Raster
    /// wieder, ohne das Etikett zu lesen. Dieselbe Farbe wird in der
    /// Fächer-Leiste und am Etikett der Kachel benutzt, damit beides
    /// zusammenfindet.
    ///
    /// ⚠️ Die Zuordnung liegt bewusst HIER und nicht in `MediaCategory`: Das
    /// Modell soll nichts über Farben wissen (und `MediaLibraryManager`
    /// importiert kein SwiftUI).
    static func categoryColor(_ category: MediaCategory) -> Color {
        switch category {
        case .uncategorized: return .secondary
        case .meme: return .pink
        case .overlay: return .purple
        case .logo: return .orange
        case .intro: return .red
        case .transition: return .teal
        case .greenscreen: return .green
        case .animation: return .indigo
        case .background: return .blue
        case .other: return .gray
        }
    }

    /// Liefert für einen Tonart-String (z.B. "C-Dur", "A-Moll") eine
    /// eigene Farbe entlang des Farbspektrums. WICHTIG: Swifts
    /// eingebauter `Hasher`/`hashValue` ist bewusst NICHT geeignet – der
    /// ist pro App-Start zufällig neu ge-seedet (Schutz gegen
    /// Hash-Flooding-Angriffe), dieselbe Tonart hätte also nach jedem
    /// Neustart eine andere Farbe. Stattdessen ein simpler, eigener
    /// djb2-artiger String-Hash, der bei gleichem Eingabestring IMMER
    /// denselben Wert liefert – die Farbe einer Tonart bleibt so über
    /// App-Neustarts hinweg stabil.
    static func keyColor(for key: String) -> Color {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .secondary }

        var hash: UInt64 = 5381
        for scalar in trimmed.unicodeScalars {
            hash = hash &* 33 &+ UInt64(scalar.value)
        }

        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.62, brightness: 0.82)
    }

    /// Liefert für einen BPM-Wert eine Verlaufsfarbe: 60 BPM und langsamer
    /// = Rot, 160 BPM und schneller = Grün, dazwischen ein stufenloser
    /// Übergang über den Farbkreis (Rot -> Gelb -> Grün). Werte außerhalb
    /// von [60...160] werden geklemmt, statt die Farbe darüber hinaus
    /// weiterlaufen zu lassen (siehe Anforderung "danach nur noch Grün").
    static func bpmColor(for bpm: Int) -> Color {
        let lowerBound = 60.0
        let upperBound = 160.0
        let clampedBPM = Double(bpm).clamped(to: lowerBound...upperBound)
        let fraction = (clampedBPM - lowerBound) / (upperBound - lowerBound) // 0...1

        // Hue 0.0 = Rot, Hue ~0.33 = Grün – die Fraction läuft linear
        // dazwischen, sodass mittlere Tempi (~110 BPM) ein Gelb/Orange
        // ergeben.
        let hue = fraction * (1.0 / 3.0)
        return Color(hue: hue, saturation: 0.75, brightness: 0.82)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
