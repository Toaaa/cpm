import Foundation
import AVFoundation
import SwiftUI

/// NEU (Bibliothek-Feature, Phase 7): Zentraler, app-weiter Player für die
/// Musik-/Soundeffekt-Tracks der Bibliothek (Tabs "Musik"/"Soundeffekte",
/// siehe SoundLibraryView/SoundFileRowView/WaveformView). Bewusst ein
/// Singleton wie `FileSystemService.shared` (es kann ohnehin immer nur
/// EIN Track gleichzeitig laufen, ein Instanz-Objekt pro View wäre falsch)
/// – aber zusätzlich `@Observable`, damit jede Zeile, die gerade den
/// aktuell spielenden Track anzeigt, automatisch auf Play/Pause/
/// Fortschritt reagiert, ohne dass die App dafür extra über
/// `.environment(...)` injiziert werden müsste. Views greifen einfach
/// direkt auf `AudioPlaybackService.shared` zu.
@MainActor
@Observable
final class AudioPlaybackService {
    static let shared = AudioPlaybackService()

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?

    // NEU: Merkt sich, ob der Security-Scope auf `mediaFolderURL` gerade
    // für den aktuell laufenden Player offen ist – der Scope wird beim
    // `play(...)` geöffnet und bleibt (anders als beim reinen Kopieren in
    // FileSystemService, wo `defer` sofort am Ende der Funktion schließt)
    // für die GESAMTE Lebensdauer des Players offen, weil `AVAudioPlayer`
    // während des Abspielens jederzeit erneut von der Datei lesen können
    // muss. Geschlossen wird er ausschließlich in `stop()`.
    private var mediaFolderAccessGranted = false

    /// NEU (Performance, Ruckler beim Track-Start): Erkennt veraltete
    /// Hintergrund-Ladevorgänge (siehe `play(soundFile:category:startingAt:)`
    /// unten) – wird bei JEDEM `stop()`/`play(...)`-Aufruf neu vergeben,
    /// damit ein noch laufender, aber inzwischen überholter Ladevorgang
    /// (z.B. weil der Nutzer kurz hintereinander mehrere Tracks anklickt,
    /// oder explizit gestoppt hat) beim Fertigwerden erkennt, dass er nicht
    /// mehr "der Aktuelle" ist, und sich sauber zurückzieht statt eine
    /// längst überholte Wiedergabe zu starten.
    private var loadToken = UUID()

    /// Die `id` des `SoundFile`, das gerade geladen ist (unabhängig davon,
    /// ob es aktuell läuft oder pausiert ist). `nil` = kein Track geladen.
    var currentlyPlayingID: UUID?
    /// Aktuelle Abspielposition in Sekunden, wird per Timer laufend
    /// aktualisiert (siehe `startProgressTimer`) – Grundlage für den
    /// Playhead in `WaveformView`.
    var currentTime: TimeInterval = 0
    /// Ob der geladene Track gerade tatsächlich läuft (im Unterschied zu
    /// "geladen, aber pausiert").
    var isPlaying: Bool = false

    // NEU (Startup-Warmup): `true`, sobald `warmUpAudioEngine()`
    // durchgelaufen ist. Grundlage für das graue Lade-Overlay beim
    // App-Start (siehe AppStartupOverlayView) – erst wenn dieses Flag
    // `true` wird, blendet das Overlay aus und die App wird bedienbar.
    // Start `false`: die App ist erst nutzbar, NACHDEM der Warmup gelaufen
    // ist.
    var isAudioEngineReady: Bool = false

    private init() {}

    // MARK: - Startup-Warmup

    /// NEU (Startup-Warmup, Bugfix "Delay beim allerersten Play"): Der
    /// erste `AVAudioPlayer(contentsOf:)`/`.play()`-Aufruf in der gesamten
    /// App-Laufzeit löst auf macOS eine einmalige, DATEIUNABHÄNGIGE
    /// Lazy-Initialisierung der kompletten Core-Audio-HAL aus (Audio-
    /// Geräte enumerieren, Default-Output aufbauen, Codec-Komponenten
    /// laden) – GENAU DAS verursacht das spürbare ~3s-Delay, das bisher
    /// erst beim ersten Klick des Nutzers auf einen Track auftrat. Jeder
    /// weitere `play(soundFile:category:)`-Aufruf danach ist sofort, weil
    /// die HAL dann schon initialisiert ist.
    ///
    /// Wird EINMALIG ganz am Anfang der App-Laufzeit aufgerufen (siehe
    /// `AppStartupOverlayView`, hinter der das grau verdeckt passiert),
    /// BEVOR der Nutzer überhaupt Gelegenheit hatte, auf Play zu drücken.
    /// Spielt dafür einen winzigen, im Code selbst erzeugten stillen
    /// WAV-Buffer lautlos ab – der Inhalt ist irrelevant, es geht
    /// ausschließlich darum, denselben Codepfad (`AVAudioPlayer`) wie
    /// beim echten Abspielen einmal "anzustoßen".
    ///
    /// BEWUSST unabhängig vom Media Ordner/`BookmarkService`: Die
    /// Silence-Daten liegen komplett im Speicher, es wird keine externe
    /// Datei gelesen – der Warmup funktioniert dadurch auch, wenn der
    /// Nutzer noch gar keinen Media Ordner ausgewählt hat, und braucht
    /// keinen Security-Scope.
    /// NEU (Swift-6-Rennen, Bugfix): Die teure Arbeit (Core-Audio-HAL
    /// anstoßen) läuft in einem `Task.detached` und damit weiterhin NEBEN
    /// dem Main Thread – nur das Setzen des Flags passiert auf dem Main
    /// Actor.
    ///
    /// Vorher war diese Funktion `nonisolated`: Wird eine `nonisolated
    /// async`-Funktion aus einem MainActor-Kontext heraus aufgerufen,
    /// läuft ihr Rumpf auf dem generischen Executor. Das `defer { ... }`
    /// unten schrieb `isAudioEngineReady` dadurch aus einem
    /// HINTERGRUND-Thread in beobachteten Zustand – genau das löst die
    /// Observation-Benachrichtigung aus, die SwiftUI dann von dort aus in
    /// eine laufende View-Aktualisierung hineinfeuert.
    func warmUpAudioEngine() async {
        await Task.detached(priority: .userInitiated) {
            guard let silentData = Self.makeSilentWAVData(durationSeconds: 0.05) else { return }

            do {
                let warmupPlayer = try AVAudioPlayer(data: silentData)
                warmupPlayer.volume = 0
                warmupPlayer.prepareToPlay()
                warmupPlayer.play()
                // Kurz warten, bis die (lautlose) Wiedergabe – und damit die
                // eigentlich relevante Initialisierung – tatsächlich
                // durchgelaufen ist, statt die Funktion sofort wieder zu
                // verlassen und den Player dabei mitten in der Initialisierung
                // zu unterbrechen.
                try? await Task.sleep(nanoseconds: 150_000_000)
                warmupPlayer.stop()
            } catch {
                print("⚠️ Audio-Warmup fehlgeschlagen: \(error)")
            }
        }.value

        isAudioEngineReady = true
    }

    /// Erzeugt einen minimalen, gültigen 16-bit-Mono-PCM-WAV-`Data`-Blob
    /// mit reiner Stille – reine Byte-Konstruktion nach dem
    /// Standard-WAV/RIFF-Header, ohne Abhängigkeit von einer gebündelten
    /// Asset-Datei. `durationSeconds` bestimmt nur, wie viele Stille-Samples
    /// angehängt werden (0.05s genügen, es muss nichts hörbar sein).
    /// NEU: `nonisolated`, weil reine Byte-Arithmetik ohne jeden Zugriff
    /// auf Zustand – wird aus dem `Task.detached` in `warmUpAudioEngine()`
    /// heraus aufgerufen (siehe dort). Ohne `nonisolated` wäre die Methode
    /// als Member eines `@MainActor`-Typs selbst MainActor-isoliert und
    /// könnte dort gar nicht aufgerufen werden.
    nonisolated private static func makeSilentWAVData(durationSeconds: Double, sampleRate: UInt32 = 44100) -> Data? {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let sampleCount = max(1, Int(durationSeconds * Double(sampleRate)))
        let dataSize = UInt32(sampleCount * Int(blockAlign))

        var data = Data()

        func append(_ string: String) {
            data.append(string.data(using: .ascii)!)
        }
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func append(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        // RIFF-Header
        append("RIFF")
        append(UInt32(36 + dataSize))
        append("WAVE")

        // fmt-Chunk
        append("fmt ")
        append(UInt32(16)) // Chunk-Größe für PCM
        append(UInt16(1)) // Audio-Format 1 = PCM
        append(channels)
        append(sampleRate)
        append(byteRate)
        append(blockAlign)
        append(bitsPerSample)

        // data-Chunk: reine Stille (Nullbytes)
        append("data")
        append(dataSize)
        data.append(Data(count: Int(dataSize)))

        return data
    }

    /// Startet die Wiedergabe eines Tracks. Läuft bereits ein anderer (oder
    /// derselbe) Track, wird dieser zuerst über `stop()` beendet – ein
    /// erneuter Klick auf das Play-Icon eines Tracks startet ihn laut
    /// Anforderung IMMER von vorne (bzw. ab `seconds`), nie an der Stelle
    /// weiter, an der zuvor pausiert wurde.
    ///
    /// GEÄNDERT (Performance-Bugfix, "Ruckeln beim Start eines Tracks"):
    /// `AVAudioPlayer(contentsOf:)` liest und dekodiert die KOMPLETTE Datei
    /// synchron, während sie erzeugt wird – bei größeren/komprimierten
    /// Dateien (v.a. MP3/AAC) kann das spürbar dauern. `play(...)` wird
    /// direkt aus einem Button-Tap heraus aufgerufen, lief also bisher
    /// GENAU auf dem Hauptthread – die komplette UI fror für diesen Moment
    /// ein. Das eigentliche Laden/Dekodieren läuft jetzt in einem
    /// `Task.detached` (bewusst detached, nicht nur `Task { }` – ein
    /// simples `Task { }` würde die Isolation des aufrufenden Kontexts
    /// erben und liefe dadurch, da `play(...)` aus einem MainActor-
    /// isolierten Button-Handler heraus aufgerufen wird, weiterhin auf dem
    /// Hauptthread). Nur das kurze Zuweisen der fertig geladenen Instanz
    /// und `.play()` selbst (beides praktisch instantan) passiert
    /// anschließend zurück auf dem Main Actor.
    func play(soundFile: SoundFile, category: SoundFileCategory, startingAt seconds: TimeInterval = 0) {
        stop()

        guard let mediaFolderURL = BookmarkService.shared.mediaFolderURL else {
            print("Media Ordner ist nicht konfiguriert – Wiedergabe nicht möglich.")
            return
        }

        let fileURL = FileSystemService.shared.soundFileURL(fileName: soundFile.fileName, category: category)

        // NEU: Eigener Token für DIESEN Ladevorgang – `stop()` (auch das
        // ganz oben in dieser Funktion) vergibt bereits einen neuen Token,
        // hier wird zusätzlich einer speziell für diesen Aufruf gesetzt,
        // gegen den der Hintergrund-Task am Ende vergleicht.
        let token = UUID()
        loadToken = token

        // WICHTIG: Der Security-Scope muss VOR dem Verlassen dieser
        // (synchronen) Funktion geöffnet werden, nicht erst im
        // Hintergrund-Task – sonst könnte sich der Zustand von
        // `mediaFolderURL` zwischenzeitlich ändern, während der Task noch
        // unterwegs ist.
        let accessGranted = mediaFolderURL.startAccessingSecurityScopedResource()

        Task.detached(priority: .userInitiated) { [weak self] in
            // Der teure Teil (Datei lesen + dekodieren) läuft hier, fernab
            // vom Main Actor/der UI.
            var loadedPlayer: AVAudioPlayer?
            do {
                let newPlayer = try AVAudioPlayer(contentsOf: fileURL)
                newPlayer.currentTime = min(max(0, seconds), newPlayer.duration)
                newPlayer.prepareToPlay()
                loadedPlayer = newPlayer
            } catch {
                print("Fehler beim Abspielen der Audiodatei: \(error)")
                loadedPlayer = nil
            }

            await MainActor.run {
                guard let self else {
                    if accessGranted { mediaFolderURL.stopAccessingSecurityScopedResource() }
                    return
                }

                // Inzwischen wurde ein NEUERER Track angefordert oder
                // explizit gestoppt (`stop()` vergibt ebenfalls einen neuen
                // Token) – dieser jetzt veraltete Ladevorgang wird
                // verworfen, inkl. Freigabe des hier oben geöffneten Scopes.
                guard self.loadToken == token, let loadedPlayer else {
                    if accessGranted { mediaFolderURL.stopAccessingSecurityScopedResource() }
                    return
                }

                self.mediaFolderAccessGranted = accessGranted
                // NEU (Einstellungen-Ausbau): Die Startlautstärke kommt aus
                // den Einstellungen (siehe `LibrarySettings.playbackVolume`).
                // Bewusst hier beim Übernehmen des Players und nicht schon
                // im Hintergrund-Task – der Zugriff auf die Einstellungen
                // gehört auf den Main Actor, wo sie auch verändert werden.
                loadedPlayer.volume = Float(min(max(AppSettingsStore.shared.data.library.playbackVolume, 0), 1))
                loadedPlayer.play()

                self.player = loadedPlayer
                self.currentlyPlayingID = soundFile.id
                self.currentTime = loadedPlayer.currentTime
                self.isPlaying = true
                self.startProgressTimer()
            }
        }
    }

    /// Play/Pause-Umschaltung für den Play-Button in `SoundFileRowView`:
    /// Ist GENAU dieser Track bereits geladen, wird nur pausiert/
    /// fortgesetzt (Position bleibt erhalten). Ist ein ANDERER Track (oder
    /// noch gar keiner) geladen, wird `play(...)` aufgerufen, was den neuen
    /// Track wie beschrieben von vorne startet.
    func togglePlayPause(soundFile: SoundFile, category: SoundFileCategory) {
        if currentlyPlayingID == soundFile.id, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopProgressTimer()
            } else {
                player.play()
                isPlaying = true
                startProgressTimer()
            }
        } else {
            play(soundFile: soundFile, category: category)
        }
    }

    /// NEU (Leertaste-Pause, Bibliothek): Reine Pause-Funktion ohne
    /// `soundFile`/`category`-Parameter – anders als `togglePlayPause`
    /// (das gezielt EINEN bestimmten Track an-/ausschaltet) wird hier nur
    /// pausiert, WENN gerade überhaupt etwas läuft; startet nichts neu und
    /// setzt auch nichts fort. Grundlage für den Leertaste-Shortcut in
    /// `SoundLibraryView`/`MediaAssetsView` – der kennt (und braucht)
    /// keinen konkreten `SoundFile`, nur "pausier das, was gerade läuft".
    func pause() {
        guard let player, player.isPlaying else { return }
        player.pause()
        isPlaying = false
        stopProgressTimer()
    }

    /// NEU (Leertaste-Fortsetzen, Bibliothek): Gegenstück zu `pause()` –
    /// setzt EXAKT an der Stelle fort, an der zuvor pausiert wurde (im
    /// Unterschied zu `play(soundFile:category:startingAt:)`, das den
    /// Track immer von vorne startet). Setzt ebenfalls KEINEN neuen Track
    /// auf, sondern wirkt nur, wenn aktuell ein Track geladen, aber
    /// pausiert ist – ist gar nichts geladen (`player == nil`) oder läuft
    /// bereits etwas, passiert nichts.
    func resume() {
        guard let player, !player.isPlaying else { return }
        player.play()
        isPlaying = true
        startProgressTimer()
    }

    /// NEU (Leertaste-Pause/Fortsetzen, Bibliothek): Kombiniert `pause()`
    /// und `resume()` zu einem einzigen Toggle, passend zu EINEM
    /// Leertasten-Shortcut, der abwechselnd pausieren/fortsetzen soll
    /// (siehe `TypeToFocusSearchModifier`). Läuft aktuell etwas, wird
    /// pausiert; ist etwas geladen, aber pausiert, wird fortgesetzt; ist
    /// gar nichts geladen, passiert nichts (beide Aufrufe sind dann
    /// No-Ops).
    func togglePauseResume() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    /// Beendet die Wiedergabe vollständig (nicht nur pausiert) und gibt
    /// den Security-Scope auf den Media Ordner wieder frei. Wird sowohl
    /// explizit (z.B. bevor ein neuer Track startet) als auch intern
    /// aufgerufen, wenn ein Track von selbst zu Ende gelaufen ist (siehe
    /// `tick()`).
    func stop() {
        // NEU: Invalidiert JEDEN noch laufenden Hintergrund-Ladevorgang aus
        // `play(...)` – der vergleicht seinen eigenen Token beim
        // Fertigwerden gegen diesen hier und bricht ab, falls sie nicht
        // mehr übereinstimmen (siehe dortiger Kommentar).
        loadToken = UUID()

        stopProgressTimer()
        player?.stop()
        player = nil
        currentlyPlayingID = nil
        currentTime = 0
        isPlaying = false

        if mediaFolderAccessGranted, let mediaFolderURL = BookmarkService.shared.mediaFolderURL {
            mediaFolderURL.stopAccessingSecurityScopedResource()
        }
        mediaFolderAccessGranted = false
    }

    /// Springt innerhalb des GERADE geladenen Tracks an eine bestimmte
    /// Position (Klick auf die Waveform, siehe `WaveformView.onSeek`).
    /// Lädt keinen neuen Track – falls aktuell nichts läuft, passiert
    /// nichts.
    /// NEU (Zuschnitt-Editor): Die Abspielposition GENAU zum jetzigen
    /// Zeitpunkt.
    ///
    /// ⚠️ WARUM ZUSÄTZLICH ZU `currentTime`: Das wird von einem Timer nur
    /// 20×/s nachgeführt – für einen Fade von 200 ms wären das gerade vier
    /// Stufen, also hörbares Treppchen. Hier wird direkt am Player gefragt.
    var preciseTime: TimeInterval { player?.currentTime ?? 0 }

    /// NEU (Zuschnitt-Editor): Lautstärke des laufenden Players setzen.
    ///
    /// Damit lässt sich ein Fade HÖRBAR machen, ohne die Datei vorher
    /// rendern zu müssen – der Editor bildet den geplanten Verlauf damit
    /// live nach (siehe `AudioTrimEditorView.previewGain`).
    func setPlaybackVolume(_ volume: Double) {
        player?.volume = Float(min(max(volume, 0), 1))
    }

    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        player.currentTime = min(max(0, seconds), player.duration)
        currentTime = player.currentTime
    }

    // MARK: - Fortschritts-Timer

    /// 0.05s-Intervall (20x/Sekunde) für einen flüssig animierten Playhead
    /// in `WaveformView`, ohne dafür einen `AVAudioPlayerDelegate`
    /// einrichten zu müssen – reines Polling ist hier einfacher und für
    /// diesen Zweck völlig ausreichend.
    private func startProgressTimer() {
        stopProgressTimer()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            // NEU: Der Timer-Block ist nicht actor-isoliert, `tick()` ist es
            // seit der `@MainActor`-Umstellung aber sehr wohl.
            // `assumeIsolated` ist hier nachweislich korrekt: Der Timer
            // wurde unten explizit an `RunLoop.main` gehängt, feuert also
            // garantiert auf dem Main Thread. Eine Prüfung zur Laufzeit
            // (statt einer Annahme) wäre hier unnötiger Overhead in einem
            // 20x/Sekunde-Pfad.
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        // `.common` statt dem Default-`RunLoop.Mode`, damit der Timer auch
        // während UI-Interaktionen (z.B. Scrollen der Track-Liste) NICHT
        // pausiert – sonst würde der Playhead beim Scrollen kurz einfrieren.
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    /// Wird vom Timer aufgerufen: aktualisiert `currentTime` und erkennt,
    /// wenn der Track von SELBST zu Ende gelaufen ist (im Unterschied zu
    /// einem bewussten `pause()`, bei dem der Timer ja bereits gestoppt
    /// wurde und `tick()` gar nicht mehr aufgerufen wird) – in dem Fall
    /// wird komplett gestoppt (inkl. Freigabe des Security-Scopes), statt
    /// den Player einfach bei `currentTime == duration` stehen zu lassen.
    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime
        if !player.isPlaying {
            stop()
        }
    }
}
