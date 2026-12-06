//
//  AudioTrim.swift
//  Cartaux Project Manager
//
//  NEU (Zuschneiden, 2026-10-02): Modell, Analyse und Datei-Erzeugung für das
//  Zuschneiden von Musik/Soundeffekten (siehe `AudioTrimEditorView`).
//
//  Bewusst getrennt von der Oberfläche: Die Rechnung („welche Abschnitte
//  bleiben übrig", „wo ist überhaupt Ton") und das Schreiben der Datei lassen
//  sich so einzeln nachvollziehen und prüfen.
//

import Foundation
import AVFoundation

// MARK: - Der Plan

/// Ein BEHALTENER Abschnitt der Originaldatei, in Sekunden.
///
/// ⚠️ WARUM DIE BEHALTENEN ABSCHNITTE DIE WAHRHEIT SIND (und nicht die
/// weggeschnittenen): Ein „Schnitt" in der Mitte zerlegt einen Abschnitt in
/// zwei. Andersherum (Abschnitte = was wegfällt) müsste die Oberfläche bei
/// jedem Ziehen die Gegenmenge rechnen – mit den behaltenen Abschnitten ist
/// das Ziehen einer Kante einfach eine Zahl, und das Ergebnis steht immer
/// direkt da.
struct AudioTrimSegment: Identifiable, Equatable {
    let id: UUID
    var start: TimeInterval
    var end: TimeInterval
    /// Einblenden an DIESEM Abschnitt (in Sekunden, ab seinem Anfang).
    var fadeIn: TimeInterval
    /// Ausblenden an DIESEM Abschnitt (in Sekunden, bis zu seinem Ende).
    var fadeOut: TimeInterval
    /// Form des Einblenders: −1 … +1 (siehe `AudioTrimPlan.curveGain`).
    var fadeInCurve: Double
    /// Form des Ausblenders: −1 … +1.
    var fadeOutCurve: Double

    init(
        id: UUID = UUID(),
        start: TimeInterval,
        end: TimeInterval,
        fadeIn: TimeInterval = 0,
        fadeOut: TimeInterval = 0,
        fadeInCurve: Double = 0,
        fadeOutCurve: Double = 0
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.fadeInCurve = fadeInCurve
        self.fadeOutCurve = fadeOutCurve
    }

    /// ⚠️ `nonisolated`: Reine Rechnung aus den beiden Zeiten. Sie wird auch
    /// aus dem `@concurrent` Renderer heraus gelesen – als MainActor-isolierte
    /// Eigenschaft wäre das in Swift 6 ein Fehler.
    nonisolated var duration: TimeInterval { max(0, end - start) }
}

/// Was am Ende aus der Datei werden soll.
struct AudioTrimPlan: Equatable {

    /// Kürzeste Blende an einem Schnitt in der Mitte.
    ///
    /// ⚠️ WARUM ÜBERHAUPT: Schneidet man mitten im Ton hart ab, entsteht ein
    /// Knacken – die Wellenform springt im Moment des Schnitts auf einen
    /// anderen Wert. Fünf Millisekunden sind zu kurz, um als „Blende" gehört
    /// zu werden, und lang genug, um das Knacken zu verhindern. Das ist der
    /// AUSGANGSPUNKT; einstellen lässt sich die Länge im Editor.
    static let defaultCutFade: TimeInterval = 0.005
    /// Wie nah ein Klick an einer Kante liegen muss, um sie zu greifen –
    /// als Anteil der Gesamtlänge (bei einer kurzen Datei ist derselbe
    /// Pixelabstand schließlich viel mehr Zeit).
    static let originalDurationTolerance: TimeInterval = 0.012

    /// Die Länge der Originaldatei.
    var originalDuration: TimeInterval
    /// Die behaltenen Abschnitte, aufsteigend und ohne Überlappung.
    ///
    /// ⚠️ DIE FADES STECKEN IN DEN ABSCHNITTEN, nicht im Plan. Ein Schnitt
    /// mitten im Ton erzeugt zwei neue Kanten – und die können (und sollen)
    /// unterschiedlich geblendet werden: das Ende des linken Teils anders als
    /// der Anfang des rechten. Ein einzelner Wert für „den Schnitt" könnte
    /// das gar nicht ausdrücken.
    var segments: [AudioTrimSegment]

    init(originalDuration: TimeInterval, segments: [AudioTrimSegment]? = nil) {
        self.originalDuration = max(0, originalDuration)
        self.segments = segments
            ?? [AudioTrimSegment(start: 0, end: max(0, originalDuration))]
    }

    // MARK: Abgeleitetes

    /// Die Länge des Ergebnisses.
    var resultDuration: TimeInterval {
        segments.reduce(0) { $0 + $1.duration }
    }

    /// Was wegfällt – für die Anzeige („− 1,32 s").
    var removedDuration: TimeInterval {
        max(0, originalDuration - resultDuration)
    }

    /// Die weggeschnittenen Bereiche, abgeleitet aus den Lücken. Grundlage
    /// für die Liste der Schnitte im Editor (dort lässt sich jeder einzeln
    /// wieder zurücknehmen).
    var cuts: [ClosedRange<TimeInterval>] {
        guard let first = segments.first else { return [] }
        var result: [ClosedRange<TimeInterval>] = []

        if first.start > 0.0001 {
            result.append(0...first.start)
        }
        for (previous, next) in zip(segments, segments.dropFirst()) where next.start - previous.end > 0.0001 {
            result.append(previous.end...next.start)
        }
        if let last = segments.last, last.end < originalDuration - 0.0001 {
            result.append(last.end...originalDuration)
        }
        return result
    }

    /// Ist am Ergebnis nichts anders als am Original?
    var isUnchanged: Bool {
        let hasAnyFade = segments.contains { $0.fadeIn > 0 || $0.fadeOut > 0 }
        return !hasAnyFade
            && segments.count == 1
            && abs(segments[0].start) < 0.0001
            && abs(segments[0].end - originalDuration) < 0.0001
    }

    /// Der Abschnitt, in dem dieser Zeitpunkt liegt (Sekunden der
    /// Originaldatei) – `nil`, wenn er weggeschnitten ist.
    func segment(containing time: TimeInterval) -> AudioTrimSegment? {
        segments.first { time >= $0.start && time <= $0.end }
    }

    /// Der Zeitpunkt der Originaldatei, der einer Stelle im ERGEBNIS
    /// entspricht (für die Vorschau: „ab welcher Sekunde der Quelldatei
    /// spiele ich das?").
    func sourceTime(forResultTime resultTime: TimeInterval) -> TimeInterval? {
        var travelled: TimeInterval = 0
        for segment in segments {
            if resultTime <= travelled + segment.duration {
                return segment.start + (resultTime - travelled)
            }
            travelled += segment.duration
        }
        return nil
    }

    // MARK: Bearbeiten

    /// Den Anfang verschieben (Anfang kürzen oder wieder heranziehen).
    ///
    /// Begrenzt auf den Bereich bis zum Ende des ersten Abschnitts – der
    /// Anfang kann das Ende nicht überholen.
    mutating func setStart(_ time: TimeInterval) {
        guard !segments.isEmpty else { return }
        let limit = segments[0].end - 0.01
        segments[0].start = min(max(0, time), max(0, limit))
    }

    /// Das Ende verschieben (Ende kürzen oder wieder heranziehen).
    mutating func setEnd(_ time: TimeInterval) {
        guard !segments.isEmpty else { return }
        let index = segments.count - 1
        let limit = segments[index].start + 0.01
        segments[index].end = max(min(originalDuration, time), min(originalDuration, limit))
    }

    /// Einen Bereich herausschneiden (auch mitten im Ton).
    ///
    /// ⚠️ DIE NEUEN INNEREN KANTEN BEKOMMEN DIE KURZE STANDARDBLENDE: Ein
    /// harter Schnitt mitten im Ton würde knacken. Die AUSSEN liegenden
    /// Fades wandern mit – wer vorne eingeblendet hat, will das nach dem
    /// Schneiden immer noch.
    mutating func remove(range: ClosedRange<TimeInterval>) {
        var result: [AudioTrimSegment] = []

        for segment in segments {
            // Kein Überschneiden: unverändert übernehmen.
            if segment.end <= range.lowerBound || segment.start >= range.upperBound {
                result.append(segment)
                continue
            }
            if segment.start < range.lowerBound {
                result.append(AudioTrimSegment(
                    start: segment.start,
                    end: range.lowerBound,
                    fadeIn: segment.fadeIn,
                    fadeOut: Self.defaultCutFade
                ))
            }
            if segment.end > range.upperBound {
                result.append(AudioTrimSegment(
                    start: range.upperBound,
                    end: segment.end,
                    fadeIn: Self.defaultCutFade,
                    fadeOut: segment.fadeOut
                ))
            }
        }
        segments = result.filter { $0.duration > 0.005 }
    }

    /// Einen Schnitt wieder zurücknehmen – die beiden angrenzenden
    /// Abschnitte werden wieder einer.
    mutating func restoreCut(_ range: ClosedRange<TimeInterval>) {
        let touching = segments.enumerated().filter { _, segment in
            abs(segment.end - range.lowerBound) < 0.02 || abs(segment.start - range.upperBound) < 0.02
        }
        guard touching.count == 2, touching[0].offset + 1 == touching[1].offset else { return }

        let first = touching[0].offset
        let merged = AudioTrimSegment(
            start: segments[first].start,
            end: segments[first + 1].end,
            fadeIn: segments[first].fadeIn,
            fadeOut: segments[first + 1].fadeOut
        )
        segments.replaceSubrange(first...(first + 1), with: [merged])
    }

    /// Der Verlauf eines Fades an der Stelle `t`.
    ///
    /// `t` wird IMMER vom LEISEN Ende aus gemessen:
    /// 0 = leise, 1 = volle Lautstärke. Für einen Einblender ist das der
    /// Anfang des Abschnitts, für einen Ausblender sein Ende.
    ///
    /// `curve`:
    ///   +1 = Die Kurve hält sich lange an der LAUTEN Seite – sie nähert sich
    ///        der vollen Lautstärke immer mehr an.
    ///   −1 = Sie bleibt lange leise und startet langsam von der minimalen
    ///        Lautstärke.
    ///    0 = gerade Linie.
    ///
    /// ⚠️ WARUM POTENZEN UND NICHT EINE BEZIERKURVE: Die Oberfläche braucht
    /// die Kurve an drei Stellen (Verjüngung der Wellenform, Hörprobe,
    /// geschriebene Datei) – eine Formel, die überall gleich ist, kann nicht
    /// auseinanderlaufen. Eine echte Bezierkurve müsste an jeder Stelle erneut
    /// ausgewertet werden.
    /// ⚠️ `nonisolated`: Reine Mathematik (keine Zustandszugriffe) – wird aus
    /// dem `@concurrent` Renderer aufgerufen.
    nonisolated static func curveGain(t: Double, curve: Double) -> Double {
        let position = min(max(t, 0), 1)
        let shape = min(max(curve, -1), 1)
        guard shape != 0 else { return position }

        // Die Grenzen 1/3 und 3 sind die Grenzen, innerhalb derer eine Blende
        // noch wie eine Blende wirkt und nicht wie ein Schalter.
        let exponent = exp(-shape * log(3.0))
        return pow(position, exponent)
    }

    /// Die Fades auf sinnvolle Längen begrenzen.
    ///
    /// ⚠️ WARUM: Ein Fade, der länger ist als sein Abschnitt, würde über ihn
    /// hinausreichen – der Verlauf läge dann auf dem nächsten Abschnitt oder
    /// im Nichts. Die Hälfte der Abschnittslänge ist die natürliche Grenze:
    /// dann treffen sich Ein- und Ausblenden genau in der Mitte.
    mutating func clampFades() {
        for index in segments.indices {
            let limit = max(0, segments[index].duration / 2)
            segments[index].fadeIn = min(max(0, segments[index].fadeIn), limit)
            segments[index].fadeOut = min(max(0, segments[index].fadeOut), limit)
        }
    }

    /// Die Summe der Lautstärke-Verläufe, wie sie beim Schreiben gesetzt
    /// werden – auch für die Hörprobe im Editor (siehe
    /// `AudioTrimEditorView.previewGain`), damit man Fades schon VOR dem
    /// Speichern hört.
    func gain(atSourceTime time: TimeInterval) -> Double {
        guard let segment = segment(containing: time) else { return 0 }

        var gain = 1.0

        // Einblenden an diesem Abschnitt: leise an seinem Anfang.
        if segment.fadeIn > 0 {
            let progress = (time - segment.start) / segment.fadeIn
            gain = min(gain, Self.curveGain(t: progress, curve: segment.fadeInCurve))
        }
        // Ausblenden an diesem Abschnitt: leise an seinem ENDE.
        if segment.fadeOut > 0 {
            let progress = (segment.end - time) / segment.fadeOut
            gain = min(gain, Self.curveGain(t: progress, curve: segment.fadeOutCurve))
        }
        return min(max(gain, 0), 1)
    }
}

// MARK: - Stille am Anfang und Ende finden

/// Sucht die erste und die letzte hörbare Stelle einer Datei.
///
/// ⚠️ WARUM DAS ÜBERHAUPT GERECHNET WIRD: Aufnahmen und gekaufte
/// Soundeffekte haben am Anfang und am Ende fast immer Stille. Die kostet
/// beim Schneiden Zeit und macht das Anlegen an der Timeline ungenau – man
/// zieht eine Datei an den Anfang und hört erst mal nichts.
import Accelerate

enum AudioSilenceAnalyzer {

    struct Result: Equatable {
        let duration: TimeInterval
        /// Zeitpunkt des ersten hörbaren Signals.
        let firstAudible: TimeInterval
        /// Zeitpunkt des letzten hörbaren Signals.
        let lastAudible: TimeInterval

        var leadingSilence: TimeInterval { max(0, firstAudible) }
        var trailingSilence: TimeInterval { max(0, duration - lastAudible) }
    }

    /// Unterhalb dieser Lautstärke gilt es als Stille. −45 dB ist bewusst
    /// niedrig angesetzt: Ein Raumboden oder ein leises Ausklingen soll NICHT
    /// als Stille durchgehen.
    /// ⚠️ `nonisolated`: reine Zahl, wird aus `analyze` (`@concurrent`) gelesen.
    nonisolated static let thresholdDecibels: Float = -45

    /// ⚠️ `nonisolated`: Hier wird die ganze Datei dekodiert. Auf dem Main
    /// Actor würde die Oberfläche für die Dauer stehen bleiben.
    ///
    /// Der Security-Scope des Media-Ordners muss vom Aufrufer offen gehalten
    /// werden (er wird über mehrere `await`-Punkte hinweg gebraucht).
    /// ⚠️ `@concurrent` IST HIER KEIN SCHMUCK: In Swift 6.2 läuft eine
    /// `nonisolated async`-Funktion per Vorgabe auf dem AKTOR DES AUFRUFERS
    /// (`nonisolated(nonsending)`). Da jede Ansicht hier MainActor-gebunden
    /// ist, bedeutete das: Das komplette Dekodieren und der Sample-Durchlauf
    /// fanden auf dem Main-Thread statt – die Oberfläche stand sekundenlang.
    /// Genau das war das „hängt extrem" beim Öffnen des Zuschnitts.
    /// `@concurrent` schickt die Arbeit auf den Nebenläufigkeits-Pool.
    @concurrent
    nonisolated static func analyze(url: URL) async -> Result? {
        guard let audioFile = try? AVAudioFile(forReading: url) else { return nil }

        let format = audioFile.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0, audioFile.length > 0 else { return nil }

        // Fenster von 5 ms: Ein einzelner Sample-Wert wäre zu zufällig
        // (ein Knackser irgendwo im Rauschen würde sonst als „hörbar"
        // gelten), 5 ms sind kurz genug für ein präzises Ergebnis.
        let windowFrames = max(1, Int(sampleRate * 0.005))
        let threshold = powf(10, thresholdDecibels / 20)
        let channelCount = Int(format.channelCount)

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(windowFrames * 200)
        ) else { return nil }

        var firstAudibleFrame: Int?
        var lastAudibleFrame = -1
        var framesRead = 0

        while true {
            buffer.frameLength = 0
            do {
                try audioFile.read(into: buffer)
            } catch {
                break
            }
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let channels = buffer.floatChannelData else { break }

            var index = 0
            while index < frames {
                let windowEnd = min(index + windowFrames, frames)
                let count = windowEnd - index

                // ⚠️ vDSP STATT SAMPLE FUER SAMPLE (2026-10-02): `vDSP_maxmgv`
                // liefert genau das, was eine Wellenform braucht – das MAXIMUM
                // DER BETRAEGE eines Vektor-Abschnitts – in Vektorinstruktionen,
                // also mehrere Werte je Takt. Vorher lief hier eine Schleife
                // Sample fuer Sample; bei einer langen Datei sind das
                // dreistellige MILLIONEN Durchlaeufe, und genau darin steckten
                // die Sekunden.
                var peak: Float = 0
                for channel in 0..<channelCount {
                    var channelPeak: Float = 0
                    vDSP_maxmgv(channels[channel] + index, 1, &channelPeak, vDSP_Length(count))
                    if channelPeak > peak { peak = channelPeak }
                }

                if peak > threshold {
                    if firstAudibleFrame == nil {
                        firstAudibleFrame = framesRead + index
                    }
                    lastAudibleFrame = framesRead + windowEnd - 1
                }
                index = windowEnd
            }
            framesRead += frames
        }

        guard let firstFrame = firstAudibleFrame, lastAudibleFrame >= 0 else {
            // Komplett still – der Aufrufer macht daraus „kein Vorschlag".
            return nil
        }

        return Result(
            duration: Double(audioFile.length) / sampleRate,
            firstAudible: Double(firstFrame) / sampleRate,
            lastAudible: Double(lastAudibleFrame) / sampleRate
        )
    }
}

// MARK: - Der Vorschlag

/// Macht aus dem Analyse-Ergebnis einen Zuschnitt-Vorschlag.
enum AudioTrimSuggestion {

    /// Was trotz Stille stehen bleibt.
    ///
    /// ⚠️ WARUM NICHT GENAU AUF DER STILLE GESCHNITTEN WIRD: Ein weiches
    /// Einsetzen (ein Becken, ein Atemzug, ein Hall) beginnt LEISE – ein
    /// Schnitt genau an der ersten hörbaren Stelle würde es anknabbern.
    /// 30 ms sind kurz genug, um nicht aufzufallen, und lang genug, um das zu
    /// verhindern.
    static let padding: TimeInterval = 0.03

    /// Erst ab so viel Stille lohnt sich ein Vorschlag – darunter wäre der
    /// Gewinn kleiner als der Puffer (also praktisch null).
    static let minimumSilence: TimeInterval = 0.08

    static func plan(from result: AudioSilenceAnalyzer.Result) -> AudioTrimPlan? {
        guard result.leadingSilence > minimumSilence || result.trailingSilence > minimumSilence else {
            return nil
        }

        let start = max(0, result.firstAudible - padding)
        let end = min(result.duration, result.lastAudible + padding)
        guard end - start > 0.05 else { return nil }

        return AudioTrimPlan(
            originalDuration: result.duration,
            segments: [AudioTrimSegment(start: start, end: end)]
        )
    }
}

// MARK: - Das Ausgabeformat

/// In welchem Format das Ergebnis geschrieben wird.
///
/// ⚠️ WAS DAS SYSTEM KANN (nachgemessen mit `/tmp/formatprobe`, 2026-10-02):
/// - **PCM** (WAV, AIFF, CAF) – ja, unkomprimiert.
/// - **AAC** (`.m4a`) – ja.
/// - **MP3** – NEIN. Es gibt im System keinen MP3-Encoder; `AVAudioFile`
///   scheitert mit `fmt?`, `AVAssetWriter` bricht schon beim Anlegen ab, und
///   selbst `afconvert` kann es nicht.
/// - **Ogg/Vorbis** – NEIN, weder Encoder noch Decoder.
///
/// Für Quellen, die sich nicht zurückschreiben lassen, gibt es deshalb eine
/// AUSWAHL (siehe `options(forSourceExtension:)`) statt einer stillen
/// Umwandlung – mit einem Satz dazu, was jede Wahl bedeutet.
enum AudioTrimOutputFormat: Equatable, Hashable {

    /// Unkomprimiert (WAV/AIFF/CAF) – das Format der Quelle bleibt erhalten.
    case linearPCM(fileExtension: String)
    /// AAC in `.m4a`.
    case aac

    /// Welche Formate für diese Quelle in Frage kommen.
    ///
    /// Genau EIN Eintrag heißt: Das Ausgangsformat ist reproduzierbar, es
    /// gibt nichts zu wählen und die Oberfläche zeigt keine Formatwahl.
    static func options(forSourceExtension sourceExtension: String) -> [AudioTrimOutputFormat] {
        switch sourceExtension.lowercased() {
        case "wav", "wave", "bwf":
            return [.linearPCM(fileExtension: "wav")]
        case "aif", "aiff", "aifc":
            return [.linearPCM(fileExtension: "aiff")]
        case "caf":
            return [.linearPCM(fileExtension: "caf")]
        case "m4a", "m4b", "mp4", "aac":
            return [.aac]
        default:
            // mp3, ogg, flac, wma … – lässt sich nicht zurückschreiben.
            // Verlustfrei (WAV) zuerst: Es kommt keine weitere
            // Kompression dazu; die Datei wird dafür größer.
            return [.linearPCM(fileExtension: "wav"), .aac]
        }
    }

    /// Kurzbezeichnung für die Formatwahl.
    var title: String {
        switch self {
        case .aac: return "M4A (komprimiert)"
        case .linearPCM(let ext): return "\(ext.uppercased()) (verlustfrei)"
        }
    }

    var fileExtension: String {
        switch self {
        case .aac: return "m4a"
        case .linearPCM(let ext): return ext
        }
    }

    nonisolated var fileType: AVFileType {
        switch self {
        case .aac: return .m4a
        case .linearPCM(let ext):
            switch ext {
            case "aiff": return .aiff
            case "caf": return .caf
            default: return .wav
            }
        }
    }

    /// Ist das Ergebnis unkomprimiert? (Für den Hinweis in der Oberfläche.)
    var isLossless: Bool {
        if case .linearPCM = self { return true }
        return false
    }

    /// Lässt sich das Ausgangsformat der Quelle damit reproduzieren?
    func matches(sourceExtension: String) -> Bool {
        fileExtension.lowercased() == sourceExtension.lowercased()
    }
}

/// Baut die Wellenform in EINEM Durchlauf durch die Datei und meldet den
/// Zwischenstand fortlaufend.
///
/// ⚠️ DREI ÜBERARBEITUNGEN, jede aus einem gemessenen Problem heraus:
///
/// 1. KEIN SEEK JE BALKEN. Die erste Fassung hat für jeden Balken
///    `file.framePosition` gesetzt und ein Häppchen gelesen. Vor allem ein
///    AAC/MP3-Decoder setzt bei jedem Sprung neu an – die Datei wurde so
///    faktisch pro Balken neu angefangen.
/// 2. EIN DURCHLAUF STATT VIER. Danach wurden die Stufen nacheinander
///    gelesen (grob → fein), also viermal dieselben Bytes. Die groben Stufen
///    entstehen jetzt rechnerisch aus der feinen.
/// 3. FORTSCHRITT WÄHREND DES LESENS (2026-10-02). Bis eben wurde die
///    fertige Form erst gemeldet, NACHDEM die ganze Datei durchgelaufen war:
///    Die Anzeige blieb bis zum Schluss leer und erschien dann auf einen
///    Schlag. Jetzt wächst sie sichtbar von links nach rechts.
///
/// ⚠️ Die Meldegrenzen sind bewusst grob (rund 24 Meldungen über die ganze
/// Datei). Jede Meldung läuft auf den MainActor und lässt die Wellenform neu
/// zeichnen – bei einer Meldung je Balken wären das 600 Neuzeichnungen von
/// jeweils 600 Balken, und DER Aufwand wäre dann größer als das Dekodieren
/// selbst.
///
/// ⚠️ `onLevel` wird mit einer IMMER gleich langen Liste aufgerufen (endgültige
/// Balkenzahl). Bereiche, die noch nicht gelesen sind, stehen auf 0. Das ist
/// Absicht: `WaveformView` leitet die Balkenbreite aus `peaks.count` ab – ein
/// wachsendes Array würde bei jeder Meldung ALLE Balken neu verteilen
/// ("Springen") statt rechts neue aufzudecken. Nebenbei bleiben dadurch die
/// einmal gezeichneten Höhen stehen, weil gegen keinen laufenden Maximalwert
/// normalisiert wird.
enum ProgressiveWaveform {

    /// Die endgültige Balkenzahl der Wellenform.
    /// ⚠️ `nonisolated`: wird in `build` (`@concurrent`) gelesen.
    nonisolated static let fineBarCount = 600

    /// Liest die Datei EINMAL der Reihe nach und meldet den jeweiligen
    /// Zwischenstand, sobald er um eine Meldegrenze weitergerückt ist.
    ///
    /// ⚠️ `nonisolated`: Hier wird dekodiert – das gehört nicht auf den Main
    /// Actor. Der Security-Scope des Media-Ordners muss vom Aufrufer offen
    /// gehalten werden.
    /// ⚠️ `@concurrent` – gleiche Begründung wie bei `AudioSilenceAnalyzer.
    /// analyze`: Ohne das läuft die Berechnung auf dem MainActor und blockiert
    /// die Oberfläche.
    @concurrent
    nonisolated static func build(
        from url: URL,
        onLevel: @escaping @Sendable ([Float]) async -> Void
    ) async {
        guard let file = try? AVAudioFile(forReading: url) else { return }

        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        let totalFrames = Int(file.length)
        guard totalFrames > 0, channelCount > 0 else { return }

        // ⚠️ WARUM HIER KOMPLETT UMGEBAUT WURDE (2026-10-02): Vorher wurde für
        // JEDEN Balken und jede Stufe einzeln `file.framePosition = offset`
        // gesetzt und ein kleines Häppchen gelesen. Das ist kein Lesen, das ist
        // ein SEEK je Fenster – und ein Decoder (vor allem AAC/MP3) muss bei
        // jedem Sprung neu ansetzen. Bei einer 30-Sekunden-Datei waren das
        // Tausende Sprünge pro Stufe, viermal hintereinander.
        //
        // Audacity und Audition machen es umgekehrt: EINMAL der Reihe nach
        // durchlesen (keine Sprünge) und dabei die Hüllkurve aufbauen. Genau
        // das passiert jetzt – die groben Stufen werden anschließend AUS DER
        // FEINEN abgeleitet und kosten gar keinen Dateizugriff mehr.
        let barCount = fineBarCount
        let sliceLength = max(1, totalFrames / barCount)

        // Nach wie vielen fertig gelesenen Balken der Stand gemeldet wird:
        // rund 24 Meldungen über die ganze Datei (siehe Doku oben, warum
        // nicht öfter).
        let emissionStep = max(1, barCount / 24)
        var nextEmissionBar = emissionStep

        // In großen Blöcken lesen: wenige Aufrufe statt Tausender, und der
        // Decoder kann durchlaufen.
        let blockFrames = 65536
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(blockFrames)
        ) else { return }

        var finePeaks = [Float](repeating: 0, count: barCount)
        var frameIndex = 0

        while frameIndex < totalFrames {
            let framesToRead = min(blockFrames, totalFrames - frameIndex)
            buffer.frameLength = 0

            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(framesToRead))) != nil,
                  let channels = buffer.floatChannelData else {
                break
            }
            let readFrames = Int(buffer.frameLength)
            guard readFrames > 0 else { break }

            // Der Kern: EIN Durchlauf ueber die Samples, und zwar in Stuecken,
            // die zu GENAU EINEM Balken gehoeren. Dadurch kann jedes Stueck als
            // Ganzes durch `vDSP_maxmgv` laufen (Maximum der Betraege) – statt
            // Sample fuer Sample zu vergleichen.
            //
            // ⚠️ DAS IST DER UNTERSCHIED ZU AUDITION/AUDACITY: Die lesen
            // dieselbe Menge Bytes, rechnen aber mit Vektorinstruktionen
            // darueber. Bei einer Stunde Material sind das ~300 Millionen
            // Sample-Vergleiche – einzeln gerechnet kostet das Sekunden,
            // vektorisiert nur Bruchteile davon.
            var local = 0
            while local < readFrames {
                let absoluteFrame = frameIndex + local
                let bar = min(barCount - 1, absoluteFrame / sliceLength)
                // Bis wohin gehoert dieses Stueck noch zu diesem Balken?
                let barEnd = (bar + 1) * sliceLength
                // ⚠️ MINDESTENS EIN SAMPLE WEITER – das ist die Korrektur eines
                // echten Fehlers (2026-10-02): `sliceLength` entsteht durch
                // GANZZAHLDIVISION, deshalb liegt `barCount * sliceLength`
                // unter Umstaenden VOR dem Dateiende. Der letzte Balken faengt
                // den Rest ab (`min(barCount - 1, …)`) – und fuer diesen Rest
                // ist `barEnd` KLEINER als die aktuelle Position. `runEnd` waere
                // dann kleiner als `local`, die Schleife liefe rueckwaerts und
                // wuerde NIE fertig. Schlimmer noch: `count` waere negativ, und
                // `vDSP_Length` macht daraus eine gigantische Zahl – der
                // Vektoraufruf haette weit ueber den Puffer hinaus gelesen.
                let runEnd = max(local + 1, min(readFrames, barEnd - frameIndex))
                let count = runEnd - local

                var value: Float = 0
                for channel in 0..<channelCount {
                    var channelPeak: Float = 0
                    vDSP_maxmgv(channels[channel] + local, 1, &channelPeak, vDSP_Length(count))
                    if channelPeak > value { value = channelPeak }
                }
                if value > finePeaks[bar] { finePeaks[bar] = value }

                local = runEnd
            }

            frameIndex += readFrames

            // Zwischenstand melden, sobald ein paar Balken dazugekommen sind.
            let filledBars = min(barCount, frameIndex / sliceLength)
            if filledBars >= nextEmissionBar {
                nextEmissionBar = min(barCount, filledBars + emissionStep)
                await onLevel(finePeaks)
            }
        }

        // Endstand melden. Nötig, weil der letzte Block nicht zwangsläufig
        // genau auf einer Meldegrenze endet – ohne diese Meldung könnte der
        // rechte Rand dauerhaft auf 0 stehen bleiben.
        await onLevel(finePeaks)
    }
}

// MARK: - Die Datei schreiben

/// Schneidet eine Audiodatei wirklich zu und schreibt das Ergebnis.
///
/// Ablauf: Die behaltenen Abschnitte werden hintereinander in eine
/// `AVMutableComposition` gelegt, die Lautstärke-Verläufe (Fades und kurze
/// Blenden an den Schnitten) hängen als `AVAudioMix` daran, und gelesen/
/// geschrieben wird über `AVAssetReader`/`AVAssetWriter`.
///
/// ⚠️ WARUM NICHT `AVAssetExportSession`: Dessen fertige Voreinstellungen
/// können entweder schneiden ODER die Tonspur bearbeiten, aber nicht beides
/// zuverlässig – und ein unkomprimiertes Ergebnis (WAV) ist damit gar nicht
/// möglich. Reader/Writer kann beides und liefert exakt den Plan.
enum AudioTrimRenderer {

    enum RenderError: LocalizedError {
        case noAudioTrack
        case nothingLeft
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noAudioTrack:
                return "In dieser Datei wurde keine Tonspur gefunden."
            case .nothingLeft:
                return "Es bliebe kein Ton übrig – es wurde nichts geschrieben."
            case .failed(let message):
                return message
            }
        }
    }

    /// ⚠️ `nonisolated`: Lesen, Umwandeln und Schreiben dauert bei einer
    /// mehrminütigen Datei spürbar – das darf nicht auf dem Main Actor laufen.
    /// Der Security-Scope des Media-Ordners muss vom Aufrufer offen gehalten
    /// werden.
    nonisolated static func render(
        plan: AudioTrimPlan,
        sourceURL: URL,
        destinationURL: URL,
        format: AudioTrimOutputFormat
    ) async throws {
        try Task.checkCancellation()
        guard sourceURL.standardizedFileURL != destinationURL.standardizedFileURL else {
            throw RenderError.failed("Die Originaldatei darf nicht als Exportziel verwendet werden.")
        }
        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let sourceTrack = audioTracks.first else { throw RenderError.noAudioTrack }

        let sourceDuration = try await asset.load(.duration)

        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw RenderError.failed("Die Tonspur konnte nicht vorbereitet werden.")
        }

        let timescale: CMTimeScale = 600
        var cursor = CMTime.zero

        for segment in plan.segments {
            let start = CMTime(seconds: segment.start, preferredTimescale: timescale)
            let end = CMTime(seconds: segment.end, preferredTimescale: timescale)
            let range = CMTimeRange(start: start, end: end)

            // Nur wirklich vorhandene Bereiche übernehmen – ein Plan kann
            // durch Rundung knapp über das Dateiende hinausreichen.
            guard range.start >= .zero, range.end <= sourceDuration, range.duration > .zero else { continue }

            do {
                try track.insertTimeRange(range, of: sourceTrack, at: cursor)
            } catch {
                throw RenderError.failed("Der Abschnitt konnte nicht übernommen werden: \(error.localizedDescription)")
            }
            cursor = cursor + range.duration
        }

        let totalDuration = cursor
        guard totalDuration > .zero else { throw RenderError.nothingLeft }

        // Lautstärke-Verläufe bauen und der Reihe nach setzen.
        let parameters = AVMutableAudioMixInputParameters(track: track)
        for ramp in volumeRamps(plan: plan) {
            parameters.setVolumeRamp(
                fromStartVolume: ramp.from,
                toEndVolume: ramp.to,
                timeRange: ramp.range
            )
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]

        // Formate: Der Leser liefert unkomprimiertes PCM, der Schreiber macht
        // daraus das Zielformat.
        let sourceAudioFile = try? AVAudioFile(forReading: sourceURL)
        let sampleRate = sourceAudioFile?.processingFormat.sampleRate ?? 44_100
        let channels = sourceAudioFile?.processingFormat.channelCount ?? 2

        let readSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let writeSettings: [String: Any]
        switch format {
        case .aac:
            writeSettings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: 256_000
            ]
        case .linearPCM(let fileExtension):
            // ⚠️ ALLE VIER `AVLinearPCM…`-SCHLÜSSEL SIND PFLICHT. Fehlt einer,
            // bricht `AVAssetWriterInput` mit einer ObjC-AUSNAHME ab – die kann
            // Swift nicht abfangen, die App stürzt ab. Nachgemessen mit
            // `/tmp/trimprobe`: erst fehlte `AVLinearPCMIsBigEndianKey`, dann
            // `AVLinearPCMIsNonInterleaved`.
            writeSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: (fileExtension == "aiff"),
                AVLinearPCMIsNonInterleaved: false
            ]
        }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: destinationURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destinationURL, fileType: format.fileType)
        } catch {
            throw RenderError.failed("Die Zieldatei konnte nicht angelegt werden: \(error.localizedDescription)")
        }

        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: writeSettings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
            throw RenderError.failed("Der Schreiber nimmt dieses Format nicht an.")
        }
        writer.add(input)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: composition)
        } catch {
            throw RenderError.failed("Die Zwischenfassung konnte nicht gelesen werden: \(error.localizedDescription)")
        }

        let output = AVAssetReaderAudioMixOutput(
            audioTracks: composition.tracks(withMediaType: .audio),
            audioSettings: readSettings
        )
        output.audioMix = mix
        guard reader.canAdd(output) else {
            throw RenderError.failed("Die Tonspur konnte nicht gelesen werden.")
        }
        reader.add(output)
        defer {
            if writer.status != .completed {
                reader.cancelReading()
                writer.cancelWriting()
                try? fileManager.removeItem(at: destinationURL)
            }
        }
        try Task.checkCancellation()
        guard reader.startReading() else {
            throw RenderError.failed(reader.error?.localizedDescription ?? "Das Lesen konnte nicht starten.")
        }
        guard writer.startWriting() else {
            throw RenderError.failed(writer.error?.localizedDescription ?? "Das Schreiben konnte nicht starten.")
        }
        writer.startSession(atSourceTime: .zero)

        while let buffer = output.copyNextSampleBuffer() {
            // Warten, bis der Schreiber wieder Platz hat – auf einem
            // Hintergrund-Task ist das der einfache, verlässliche Weg.
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing else {
                    throw RenderError.failed(writer.error?.localizedDescription ?? "Das Schreiben wurde beendet.")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard input.append(buffer) else {
                throw RenderError.failed(writer.error?.localizedDescription ?? "Die Audiodaten konnten nicht geschrieben werden.")
            }
        }

        // Der LESER wird nicht beendet (er ist beim letzten Puffer von
        // selbst am Ende), nur der SCHREIBER muss abgeschlossen werden.
        try Task.checkCancellation()
        input.markAsFinished()

        if reader.status != .completed {
            throw RenderError.failed(reader.error?.localizedDescription ?? "Das Lesen ist fehlgeschlagen.")
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RenderError.failed(writer.error?.localizedDescription ?? "Das Schreiben ist fehlgeschlagen.")
        }
    }

    /// Die Lautstärke-Verläufe des Plans, aufsteigend sortiert.
    ///
    /// Die Zeitpunkte sind die des ERGEBNISSES: Jeder Abschnitt schließt
    /// direkt an den vorigen an, also werden die Längen aufaddiert.
    ///
    /// Reihenfolge ist wichtig: Zwischen zwei Verläufen gilt der Endwert des
    /// vorigen – deshalb endet jeder Verlauf dort, wo er soll (1 bei einer
    /// Blende nach oben, 0 am Ende).
    private nonisolated static func volumeRamps(
        plan: AudioTrimPlan
    ) -> [(range: CMTimeRange, from: Float, to: Float)] {

        let timescale: CMTimeScale = 600
        func time(_ seconds: TimeInterval) -> CMTime {
            CMTime(seconds: seconds, preferredTimescale: timescale)
        }

        var ramps: [(range: CMTimeRange, from: Float, to: Float)] = []
        var cursor: TimeInterval = 0

        for segment in plan.segments {
            let start = cursor
            let end = cursor + segment.duration
            defer { cursor = end }

            guard end - start > 0.001 else { continue }
            let limit = (end - start) / 2

            if segment.fadeIn > 0 {
                let length = min(segment.fadeIn, limit)
                // Der Einblender wird in der Zeit VORWÄRTS geschrieben, der
                // Kurvenparameter läuft dabei von leise (0) nach laut (1).
                for step in 0..<Self.fadeSteps {
                    let t0 = Double(step) / Double(Self.fadeSteps)
                    let t1 = Double(step + 1) / Double(Self.fadeSteps)
                    ramps.append((
                        CMTimeRange(
                            start: time(start + length * t0),
                            duration: time(length / Double(Self.fadeSteps))
                        ),
                        Float(AudioTrimPlan.curveGain(t: t0, curve: segment.fadeInCurve)),
                        Float(AudioTrimPlan.curveGain(t: t1, curve: segment.fadeInCurve))
                    ))
                }
            }

            if segment.fadeOut > 0 {
                let length = min(segment.fadeOut, limit)
                let fadeStart = end - length
                // Auch hier läuft die Zeit vorwärts – der Kurvenparameter
                // deshalb RÜCKWÄRTS (am Ende des Abschnitts ist es leise).
                for step in 0..<Self.fadeSteps {
                    let t0 = 1 - Double(step) / Double(Self.fadeSteps)
                    let t1 = 1 - Double(step + 1) / Double(Self.fadeSteps)
                    ramps.append((
                        CMTimeRange(
                            start: time(fadeStart + length * (Double(step) / Double(Self.fadeSteps))),
                            duration: time(length / Double(Self.fadeSteps))
                        ),
                        Float(AudioTrimPlan.curveGain(t: t0, curve: segment.fadeOutCurve)),
                        Float(AudioTrimPlan.curveGain(t: t1, curve: segment.fadeOutCurve))
                    ))
                }
            }
        }

        return ramps.sorted { $0.range.start < $1.range.start }
    }

    /// Wie viele gerade Stücke eine Kurve ersetzt.
    ///
    /// ⚠️ WARUM ÜBERHAUPT STÜCKE: `setVolumeRamp` kennt nur gerade Linien.
    /// 16 Stufen sind kurz genug, dass das Ohr keine Treppchen hört, und
    /// lang genug, dass die Datei nicht mit Verläufen überladen wird.
    /// ⚠️ `nonisolated`: reine Zahl für die Schleifen im `@concurrent` Renderer.
    nonisolated private static let fadeSteps = 16
}
