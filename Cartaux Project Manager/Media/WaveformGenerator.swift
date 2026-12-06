import Foundation
import AVFoundation

/// NEU (Bibliothek-Feature, Phase 6): Reine Utility zur Erzeugung einer
/// downgesampleten Waveform-Darstellung ("Peaks") aus einer Audiodatei
/// sowie zur Ermittlung ihrer Dauer. Wird beim Import aufgerufen (siehe
/// MediaLibraryManager.generateWaveformAndDuration) und das Ergebnis
/// danach in `SoundFile.waveformPeaks`/`SoundFile.duration` gecacht –
/// `WaveformView` liest beim Rendern ausschließlich den gecachten Wert und
/// dekodiert nie die komplette Audiodatei erneut. Ist `waveformPeaks` beim
/// Anzeigen einer Zeile dennoch `nil` (z.B. weil die Berechnung beim
/// Import fehlgeschlagen ist), holt die jeweilige Row-View das einmalig
/// nach (siehe SoundFileRowView).
///
/// Bewusst kein Singleton/keine Klasse (wie z.B. `FileSystemService.shared`)
/// – eine zustandslose, rein funktionale Utility, daher ein `enum` als
/// reiner Namespace (analog zu `AppFontRegistration`).
enum WaveformGenerator {

    /// GEÄNDERT (Performance-Überarbeitung, Import): War vorher
    /// `generatePeaks(from:sampleCount:) async -> [Float]?`, das die
    /// KOMPLETTE Datei in EINEM `AVAudioPCMBuffer` einliest und erst am
    /// Ende das fertige Array zurückgibt – bei längeren Tracks sichtbar
    /// spürbar, weil die Waveform in `SoundFileRowView` dadurch nach
    /// kurzem "Nichts passiert" auf einen Schlag komplett erscheint statt
    /// kontinuierlich zu wachsen.
    ///
    /// Liest die Datei jetzt STATTDESSEN blockweise (`bucketsPerChunk`
    /// Buckets pro Lesevorgang) und ruft `onUpdate` nach jedem Block mit
    /// einem wachsenden Zwischenstand auf. Das zurückgegebene Array hat
    /// dabei IMMER die volle Länge `sampleCount` – noch nicht berechnete
    /// Buckets sind mit `0` aufgefüllt statt das Array einfach kürzer zu
    /// lassen. Das ist bewusst so: `WaveformView` leitet die Balkenbreite
    /// aus `peaks.count` ab, ein wachsendes Array würde also bei jedem
    /// Update ALLE Balken neu positionieren/skalieren ("Springen") statt
    /// nur rechts neue Balken "aufzudecken". Mit fixer Länge bleiben
    /// bereits gezeichnete Balken an ihrem Platz, und die Waveform baut
    /// sich sichtbar von links nach rechts auf – der ursprünglich
    /// gewünschte Effekt.
    ///
    /// Die Normalisierung auf `[0...1]` läuft gegen einen LAUFENDEN
    /// Maximalwert (nicht gegen den finalen, erst am Ende bekannten
    /// Maximalwert wie in der alten Implementierung) – dadurch kann sich
    /// die Höhe bereits gezeichneter Balken minimal nachjustieren, falls
    /// später im Track ein neuer, lauterer Peak auftaucht. Das ist als
    /// Trade-off bewusst in Kauf genommen: ein sanftes Nachjustieren
    /// einzelner Balkenhöhen fällt beim Zusehen kaum auf, ein abruptes
    /// "Alles springt auf die finalen Werte" am Ende dagegen schon.
    ///
    /// Pro Bucket wird weiterhin der RMS-Wert (nicht der reine
    /// Spitzenwert) über die darin liegenden Samples gebildet – siehe
    /// Kommentar der alten Implementierung, unverändert gültig.
    ///
    /// WICHTIG (Sandbox): `url` liegt im vom Nutzer gewählten Media
    /// Ordner, also außerhalb der App-Sandbox. Der Security-Scope wird
    /// hier über den gebookmarkten `mediaFolderURL` für die gesamte Dauer
    /// der Dekodierung offen gehalten, exakt wie bei
    /// `FileSystemService.copySoundFile` beim Kopieren.
    ///
    /// Ruft `onUpdate` NICHT auf, wenn der Media Ordner nicht konfiguriert
    /// ist, die Datei nicht lesbar ist, oder es sich nicht um eine
    /// gültige Audiodatei handelt – der Aufrufer behandelt das dann wie
    /// "Waveform noch nicht verfügbar" (`waveformPeaks == nil`) und
    /// versucht es beim nächsten Anzeigen der Zeile erneut (siehe
    /// `MediaLibraryManager.regenerateWaveformIfNeeded`).
    /// ⚠️ `@concurrent` (2026-10-02): Aufgerufen wird das beim Import (und
    /// einmalig, wenn eine Zeile ihre Wellenform nachholt) – bis eben auf dem
    /// MainActor, weil `nonisolated async` in Swift 6.2 auf dem Actor des
    /// Aufrufers läuft. Für die Dauer der Dekodierung stand damit die
    /// Oberfläche, und zwar pro importierter Datei einmal.
    /// `@concurrent` schickt die Arbeit auf den Nebenläufigkeits-Pool.
    /// Deshalb ist der Bookmark-Zugriff unten `await`ed: Das Bookmark selbst
    /// gehört dem MainActor.
    @concurrent
    nonisolated static func generatePeaksProgressively(
        from url: URL,
        sampleCount: Int = 200,
        onUpdate: @escaping @Sendable ([Float]) async -> Void
    ) async {
        guard !Task.isCancelled else { return }
        guard let mediaFolderURL = await BookmarkService.shared.mediaFolderURL else { return }
        let access = mediaFolderURL.startAccessingSecurityScopedResource()
        defer { if access { mediaFolderURL.stopAccessingSecurityScopedResource() } }

        guard let audioFile = try? AVAudioFile(forReading: url) else { return }

        let totalFrames = Int(audioFile.length)
        guard totalFrames > 0 else { return }

        // Keep memory independent of the length of the recording. The
        // previous buffer held 1/40 of the entire file and ignored cancellation.
        let chunkFrameCount: AVAudioFrameCount = 16_384
        guard let chunkBuffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat,
                                                 frameCapacity: chunkFrameCount) else { return }
        var accumulator = WaveformPeakAccumulator(totalFrames: totalFrames, sampleCount: sampleCount)
        var lastPublishedBucket = 0
        while !Task.isCancelled {
            do {
                try audioFile.read(into: chunkBuffer, frameCount: chunkFrameCount)
            } catch {
                return
            }
            let framesRead = Int(chunkBuffer.frameLength)
            guard framesRead > 0, let channels = chunkBuffer.floatChannelData else { break }
            let channelCount = Int(chunkBuffer.format.channelCount)
            guard channelCount > 0 else { return }
            for frame in 0..<framesRead {
                // Average channel energy, not signed samples: opposite-phase
                // stereo channels must not cancel a real waveform to silence.
                var energy: Double = 0
                for channel in 0..<channelCount {
                    let value = Double(channels[channel][frame])
                    energy += value * value
                }
                accumulator.append(meanSquare: energy / Double(channelCount))
            }
            guard !Task.isCancelled else { return }
            if accumulator.completedBucketCount >= lastPublishedBucket + 5 {
                lastPublishedBucket = accumulator.completedBucketCount
                await onUpdate(accumulator.normalizedPeaks)
            }
        }
        guard !Task.isCancelled else { return }
        await onUpdate(accumulator.normalizedPeaks)

    }

    /// Ermittelt die Gesamtdauer einer Audiodatei in Sekunden – wird
    /// zusammen mit `generatePeaksProgressively` beim Import aufgerufen
    /// und in `SoundFile.duration` gecacht (siehe Kommentar dort), damit
    /// `SoundFileRowView` die Dauer anzeigen und `WaveformView` eine
    /// Klickposition in eine Sekunde umrechnen kann, ohne die Audiodatei
    /// dafür jedes Mal erneut zu öffnen. Gleicher Security-Scope wie
    /// `generatePeaksProgressively` oben. Unverändert gegenüber der
    /// bisherigen Implementierung.
    /// ⚠️ `@concurrent`: Auch hier wird nur der Dateikopf gelesen – aber der
    /// Aufruf steht mitten im Import, und alles, was dort auf dem MainActor
    /// landet, summiert sich. (Siehe `generatePeaksProgressively`.)
    @concurrent
    nonisolated static func duration(of url: URL) async -> TimeInterval? {
        guard let mediaFolderURL = await BookmarkService.shared.mediaFolderURL else { return nil }
        let access = mediaFolderURL.startAccessingSecurityScopedResource()
        defer { if access { mediaFolderURL.stopAccessingSecurityScopedResource() } }

        guard let audioFile = try? AVAudioFile(forReading: url) else { return nil }
        let sampleRate = audioFile.processingFormat.sampleRate
        guard sampleRate > 0 else { return nil }
        return Double(audioFile.length) / sampleRate
    }
}


/// Streaming RMS buckets. The final frame belongs to the final bucket even
/// when the audio length is not divisible by the number of waveform bars.
nonisolated struct WaveformPeakAccumulator {
    let totalFrames: Int
    let sampleCount: Int
    private var processedFrames = 0
    private(set) var completedBucketCount = 0
    private var sumOfSquares: Double = 0
    private var framesInBucket = 0
    private var nextBoundary: Int
    private var peaks: [Float]

    init(totalFrames: Int, sampleCount: Int) {
        self.totalFrames = max(1, totalFrames)
        self.sampleCount = min(max(1, sampleCount), max(1, totalFrames))
        peaks = Array(repeating: 0, count: self.sampleCount)
        nextBoundary = Int(ceil(Double(self.totalFrames) / Double(self.sampleCount)))
    }

    mutating func append(meanSquare: Double) {
        guard processedFrames < totalFrames, completedBucketCount < sampleCount else { return }
        sumOfSquares += meanSquare.isFinite ? max(0, meanSquare) : 0
        framesInBucket += 1
        processedFrames += 1
        if processedFrames >= nextBoundary {
            peaks[completedBucketCount] = Float(sqrt(sumOfSquares / Double(framesInBucket)))
            completedBucketCount += 1
            nextBoundary = Int(ceil(Double(totalFrames) * Double(completedBucketCount + 1) / Double(sampleCount)))
            sumOfSquares = 0
            framesInBucket = 0
        }
    }

    var normalizedPeaks: [Float] {
        var result = peaks
        if framesInBucket > 0, completedBucketCount < sampleCount {
            result[completedBucketCount] = Float(sqrt(sumOfSquares / Double(framesInBucket)))
        }
        guard let maxPeak = result.max(), maxPeak > 0 else { return result }
        return result.map { min(1, $0 / maxPeak) }
    }
}
