import Foundation
import SwiftUI

/// NEU: Ergebnis eines Bibliothek-Imports (Musik/Soundeffekte ODER
/// Medien). Bewusst generisch statt einfach nur `[SoundFile]`/
/// `[MediaFile]` zurückzugeben, damit der Aufrufer (SoundLibraryView/
/// MediaAssetsView, Phase 10/13) auch erfährt, ob und wie viele Dateien
/// wegen eines Hash-Treffers übersprungen wurden – Grundlage für den in
/// Phase 5 empfohlenen kurzen Toast/Alert "Datei bereits in der
/// Bibliothek".
struct MediaImportResult<Item> {
    let imported: [Item]
    let duplicateCount: Int
}

/// NEU (Bibliothek-Feature): Eigener, von `ProjectManager` komplett
/// unabhängiger Manager für die Audio-/Media-Bibliothek (Tabs
/// "Musik"/"Soundeffekte"/"Medien", siehe Feature-Plan). Bewusst NICHT
/// Teil von `ProjectManager` – fachlich eine andere Domäne (eine
/// app-weite Bibliothek statt Kunden/Projekte/Rechnungen), und
/// `ProjectManager` ist mit seinen ~1400 Zeilen bereits groß genug. Die
/// Struktur hier ist trotzdem bewusst analog gehalten (gleiches
/// Lade-/Debounce-/Flush-Muster wie dort), damit sich künftige Wartung
/// nicht an zwei unterschiedliche Konventionen in derselben App gewöhnen
/// muss.
@Observable
class MediaLibraryManager {
    var library: MediaLibrary = MediaLibrary() {
        didSet {
            libraryRevision &+= 1
            // Gleicher Bugfix wie bei `ProjectManager.clients.didSet`: die
            // allererste Zuweisung in `init()` (beim Laden von der
            // Platte) soll KEINEN Save auslösen – sonst würde ein
            // fehlgeschlagenes/leeres Laden sofort als leere Bibliothek
            // dauerhaft festgeschrieben, noch bevor überhaupt ein Nutzer
            // etwas importiert hat.
            guard !isLoading else { return }

            // NEU (⌘Z/⌘⇧Z, 2026-10-02): HIER wird jede Änderung der Bibliothek
            // für „rückgängig" festgehalten – siehe `UndoService` für die
            // ausführliche Begründung, warum das an der Datenablage passiert
            // und nicht in jeder einzelnen Schreibmethode.
            //
            // ⚠️ `oldValue` ist der Zustand VOR dieser Änderung – genau der,
            // den ⌘Z wiederherstellt.
            //
            // ⚠️ DER VERGLEICH FILTERT LEERE SCHRITTE: Manche Schreibwege
            // setzen einen Wert, der schon so ist („OK" im Editor, ohne etwas
            // anzufassen). Ohne diese Prüfung entstünde ein Schritt, bei dem
            // ⌘Z sichtbar nichts tut. Der Vergleich läuft einmal je Änderung,
            // nicht je Bildwiederholung.
            let updated = library
            UndoService.shared.recordModelChange(
                before: oldValue,
                after: updated,
                summary: { Self.changeSummary(from: oldValue, to: updated) },
                restore: { [weak self] snapshot in self?.library = snapshot }
            )
            scheduleDebouncedSave()
        }
    }

    private(set) var libraryRevision: UInt64 = 0
    @ObservationIgnored let mediaAssetList = MediaAssetListCache()

    /// Was sich geändert hat, in Worten – der Titel des Rückgängig-Schritts,
    /// wenn die auslösende Funktion keinen eigenen gesetzt hat (`describe`).
    ///
    /// ⚠️ BEWUSST GROB UND NUR BEI BEDARF GERECHNET: Verglichen werden Anzahlen
    /// und Inhalte, aber erst dann, wenn der Titel wirklich gebraucht wird
    /// (siehe `UndoService.ModelChange.summary`). Eine vollständige Analyse bei
    /// jeder Änderung wäre Verschwendung – für die Anzeige genügt „Musik".
    static func changeSummary(from old: MediaLibrary, to new: MediaLibrary) -> String {
        if new.musicFiles.count > old.musicFiles.count { return "Musikdatei hinzugefügt" }
        if new.musicFiles.count < old.musicFiles.count { return "Musikdatei entfernt" }
        if new.soundEffectFiles.count > old.soundEffectFiles.count { return "Soundeffekt hinzugefügt" }
        if new.soundEffectFiles.count < old.soundEffectFiles.count { return "Soundeffekt entfernt" }
        if new.mediaAssets.count > old.mediaAssets.count { return "Mediendatei hinzugefügt" }
        if new.mediaAssets.count < old.mediaAssets.count { return "Mediendatei entfernt" }
        if new.musicFiles != old.musicFiles { return "Musik bearbeitet" }
        if new.soundEffectFiles != old.soundEffectFiles { return "Soundeffekt bearbeitet" }
        if new.mediaAssets != old.mediaAssets { return "Mediendatei bearbeitet" }
        return "Bibliothek"
    }

    // Siehe Kommentar im `didSet` von `library` oben. Startet `true`,
    // damit die initiale Zuweisung in `init()` keinen Save auslöst, und
    // wird am Ende von `init()` einmalig auf `false` gesetzt.
    private var isLoading = true

    private let store = MediaLibraryStore()

    // Debounce: mehrere schnelle Änderungen (z.B. Import mehrerer Dateien
    // per Drag & Drop hintereinander) lösen zusammen nur EINEN
    // Schreibvorgang aus, statt jede für sich einzeln – exakt dasselbe
    // Muster wie `ProjectManager.pendingSaveTask`.
    private var pendingSaveTask: Task<Void, Never>?

    /// NEU (asynchroner App-Start): Gegenstück zu
    /// `ProjectManager.isDataReady` – siehe dort für die ausführliche
    /// Begründung. Das Start-Overlay wartet auf beide Flags.
    var isDataReady: Bool = false
    var startupErrorMessage: String?

    /// GEÄNDERT (asynchroner App-Start): Lädt die Bibliothek NICHT mehr
    /// hier – `@State private var mediaLibraryManager = MediaLibraryManager()`
    /// in `CartauxProjectManagerApp` läuft synchron vor dem ersten Frame,
    /// jede Millisekunde hier verzögert also das Erscheinen des Fensters.
    /// Siehe `loadInitialData()` unten und den ausführlichen Kommentar bei
    /// `ProjectManager.init()`.
    init() {}

    /// NEU (asynchroner App-Start): Lädt `media_library.json` im
    /// Hintergrund und übernimmt das Ergebnis auf dem Main Actor. Wird
    /// genau einmal pro App-Start von `AppStartupOverlayView` aufgerufen.
    @MainActor
    func loadInitialData() async {
        guard !isDataReady else { return }

        startupErrorMessage = nil
        let loaded: MediaLibrary
        do {
            loaded = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try MediaLibraryStore.loadSynchronously() })
                }
            }
        } catch {
            startupErrorMessage = "Die Medienbibliothek konnte nicht geladen werden. \(error.localizedDescription)"
            return
        }
        guard !isDataReady else { return }

        self.library = loaded
        // Ab hier ist das initiale Laden abgeschlossen – jede weitere
        // Zuweisung an `library` löst wieder ganz normal einen Save aus.
        isLoading = false
        isDataReady = true
    }

    private func scheduleDebouncedSave() {
        pendingSaveTask?.cancel()
        let snapshot = library // Wert-Typ – sicher für den Hintergrund-Task
        let store = store
        pendingSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s Debounce
            guard !Task.isCancelled else { return }
            await store.persist(snapshot)
        }
    }

    /// Erzwingt einen sofortigen Abschluss eines eventuell noch
    /// ausstehenden Speichervorgangs. Wird beim Beenden der App
    /// aufgerufen (siehe `AppDelegate.applicationShouldTerminate`),
    /// analog zu `ProjectManager.flushPendingChangesBeforeQuit()`, damit
    /// die letzten Änderungen NICHT verloren gehen, nur weil der
    /// Debounce-Timer beim Quit noch nicht abgelaufen war.
    func flushPendingChangesBeforeQuit() async {
        guard isDataReady else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        await store.persist(library)
    }

    // NEU (Performance-Überarbeitung, Import): Rein UI-seitiger Status
    // "wird gerade importiert" – bewusst NICHT Teil von `library`/
    // `SoundFile` (kein `didSet`-Trigger, keine Persistenz nötig, ein
    // abgebrochener Import soll beim nächsten App-Start nicht als
    // hängender Eintrag wieder auftauchen). `SoundLibraryView` liest das
    // direkt, um über der eigentlichen Track-Liste eine Platzhalter-Zeile
    // pro noch laufendem Import anzuzeigen (siehe PendingImportRowView).
    struct PendingSoundImport: Identifiable, Equatable {
        let id = UUID()
        let displayName: String
        let category: SoundFileCategory
    }

    var pendingSoundImports: [PendingSoundImport] = []

    // MARK: - Import (Musik/Soundeffekte)
    //
    // GEÄNDERT (Performance-Überarbeitung): War vorher eine synchrone
    // `for`-Schleife, die `contentHash(of:)` UND `copySoundFile(...)` für
    // jede Datei NACHEINANDER auf dem Main Thread aufgerufen hat, BEVOR
    // überhaupt ein Eintrag in `library` erschien – bei größeren/
    // mehreren Dateien spürbar blockierend ("Ruckeln", siehe
    // Nutzer-Feedback).
    //
    // Läuft jetzt `async` und verarbeitet alle Dateien NEBENLÄUFIG über
    // eine `TaskGroup`: Hash-Prüfung und Kopieren laufen dadurch
    // automatisch abseits des Main Threads, die UI bleibt währenddessen
    // responsiv. Für jede Datei wird SOFORT (noch bevor gehasht/kopiert
    // wurde) ein `PendingSoundImport`-Platzhalter angelegt, damit der
    // Import in der Liste unmittelbar sichtbar wird – der eigentliche
    // `SoundFile`-Eintrag ersetzt den Platzhalter, sobald genau DIESE
    // Datei fertig kopiert ist (nicht erst, wenn ALLE fertig sind).
    //
    // Der Titel wird weiterhin initial aus dem Dateinamen (ohne Endung)
    // abgeleitet – der Nutzer kann ihn danach jederzeit über
    // `renameSoundFile`/`updateSoundFileMetadata` ändern.
    //
    // Rückgabewert ist nur noch die Anzahl übersprungener Duplikate
    // (Grundlage für den Hinweis-Alert in `SoundLibraryView`) – der
    // Aufrufer awaited das Ergebnis aus einem eigenen `Task`, damit auch
    // der Aufruf selbst nicht blockiert.
    //
    // TRADE-OFF: Da die Duplikat-Prüfung jetzt parallel statt sequenziell
    // läuft, werden zwei INHALTSGLEICHE Dateien, die im selben Rutsch
    // (z.B. per Drag & Drop) importiert werden, in seltenen Fällen beide
    // importiert statt die zweite als Duplikat der ersten zu erkennen
    // (die sequenzielle Variante hätte das erkannt, weil die erste zu
    // dem Zeitpunkt schon in `library` stand). Duplikate gegenüber
    // bereits VORHANDENEN Bibliothek-Einträgen werden weiterhin zuverlässig
    // erkannt.
    @discardableResult
    func importSoundFiles(sourceURLs: [URL], category: SoundFileCategory) async -> Int {
        var pendingIDs: [URL: UUID] = [:]
        for sourceURL in sourceURLs {
            let pending = PendingSoundImport(
                displayName: sourceURL.deletingPathExtension().lastPathComponent,
                category: category
            )
            pendingIDs[sourceURL] = pending.id
            pendingSoundImports.append(pending)
        }

        return await withTaskGroup(of: Bool.self) { group in
            for sourceURL in sourceURLs {
                guard let pendingID = pendingIDs[sourceURL] else { continue }

                group.addTask {
                    // ⚠️ KORREKTUR (2026-10-02, gemessen): Hier stand vorher,
                    // das laufe NICHT auf dem Main Thread, weil
                    // `MediaLibraryManager` nicht `@MainActor`-isoliert sei.
                    // Das ist FALSCH – das Projekt setzt
                    // SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor, damit ist
                    // diese Klasse (und jeder TaskGroup-Kindtask darin)
                    // MainActor-gebunden. Nachgewiesen mit
                    // `MainActor.assumeIsolated` in einem Kindtask: true.
                    //
                    // Der Block selbst läuft also weiterhin auf dem
                    // MainActor (das ist für die Buchhaltung unten auch
                    // richtig und gewollt – sie greift auf `library` zu),
                    // aber die SCHWEREN Aufrufe holen sich ihre Arbeit
                    // ausdrücklich weg: `contentHash`/`copySoundFile` sind
                    // `@concurrent` und laufen dadurch auf dem
                    // Nebenläufigkeits-Pool. Vorher blockierte das Hashen
                    // und Kopieren jeder Datei die Oberfläche.
                    let hash = await FileSystemService.shared.contentHash(of: sourceURL)

                    let isDuplicate = await MainActor.run {
                        hash != nil && self.library.soundFiles(for: category).contains(where: { $0.contentHash == hash })
                    }
                    if isDuplicate {
                        await MainActor.run {
                            self.pendingSoundImports.removeAll { $0.id == pendingID }
                        }
                        return true
                    }

                    guard let fileName = await FileSystemService.shared.copySoundFile(sourceURL: sourceURL, category: category) else {
                        await MainActor.run {
                            self.pendingSoundImports.removeAll { $0.id == pendingID }
                        }
                        return false
                    }

                    // ⚠️ Der Aufbau des Modelleintrags gehört in den
                    // MainActor-Block, nicht in den Nebenläufigkeits-Teil: Ein
                    // `SoundFile` ist MainActor-isoliert (Default-Isolation des
                    // Projekts), und das Auflösen des Dateipfads liest das
                    // Bookmark. Der Compiler weist genau darauf hin – in Swift 6
                    // wäre es ein Fehler, kein Hinweis.
                    let title = sourceURL.deletingPathExtension().lastPathComponent

                    await MainActor.run {
                        let newFile = SoundFile(title: title, fileName: fileName, category: category, contentHash: hash)
                        let fileURL = FileSystemService.shared.soundFileURL(fileName: fileName, category: category)
                        self.pendingSoundImports.removeAll { $0.id == pendingID }
                        switch category {
                        case .music: self.library.musicFiles.append(newFile)
                        case .soundEffect: self.library.soundEffectFiles.append(newFile)
                        }
                        self.generateWaveformAndDuration(for: newFile.id, category: category, fileURL: fileURL)
                    }
                    return false
                }
            }

            var duplicateCount = 0
            for await wasDuplicate in group where wasDuplicate {
                duplicateCount += 1
            }
            return duplicateCount
        }
    }

    /// NEU: Analog zu `importSoundFiles`, für den "Medien"-Tab. BEWUSST
    /// Ohne INHALTS-Prüfung – `MediaFile` hat (anders als `SoundFile`) kein
    /// `contentHash`-Feld, da Phase 5 die Hash-Deduplizierung explizit nur
    /// für `musicFiles`/`soundEffectFiles` vorsieht. Beliebige Dateitypen
    /// werden 1:1 kopiert, kein Waveform/keine Dauer. Dasselbe Video aus
    /// einer anderen Quelle wird also weiterhin erneut importiert; bei
    /// großen Dateien wäre ein vollständiger Hash hier auch unverhältnismäßig
    /// teuer (er würde jede Datei ein zweites Mal komplett lesen).
    ///
    /// GEÄNDERT (Bugfix „Drag ins Medien-Fenster erzeugt Kopien\"): Trotzdem
    /// wird jetzt EIN Fall erkannt – eine Datei, die schon IM Media Ordner
    /// liegt (siehe `FileSystemService.isInsideMediaFolder`). Das ist der
    /// Drag aus der Bibliothek selbst: Wer eine Kachel im Medien-Tab anfasst
    /// und über demselben Fenster loslässt, bekam bisher eine zweite Kopie
    /// samt UUID-Präfix, weil der Zielname belegt war. Diese Erkennung
    /// braucht keinerlei Dateizugriff (reiner Pfadvergleich) und kann
    /// deshalb auch nicht versehentlich einen echten Neu-Import blockieren.
    ///
    /// GEÄNDERT (Performance): Ist jetzt `async` und kopiert die Dateien auf
    /// dem nebenläufigen Thread-Pool statt synchron auf dem Main Thread –
    /// mehrere bzw. große Medien-Dateien (Videos!) blockierten die
    /// komplette Oberfläche vorher für die gesamte Kopierdauer. Zusätzlich
    /// wird das Modell am Ende EINMAL gesammelt aktualisiert (statt einer
    /// Mutation pro Datei), was nur einen einzigen Debounce-Save auslöst.
    /// Gleiches Muster wie `importSoundFiles`.
    @discardableResult
    func importMediaFiles(sourceURLs: [URL]) async -> MediaImportResult<MediaFile> {
        var imported: [MediaFile] = []
        // NEU (Bugfix „Drag ins Medien-Fenster erzeugt Kopien"): Zählt
        // Dateien, die übersprungen wurden, weil sie bereits IM Media Ordner
        // liegen (siehe `FileSystemService.isInsideMediaFolder`) – also
        // nichts anderes als ein Drag aus der Bibliothek selbst. Das
        // `MediaImportResult` hatte dafür schon ein Feld, es wurde bisher
        // nur nie gefüllt.
        var duplicateCount = 0

        for sourceURL in sourceURLs {
            // NEU (Einstellungen-Ausbau): Das Überspringen lässt sich
            // abschalten (siehe `LibrarySettings.skipDuplicatesOnImport`).
            // Dann wird – wie vor der Einführung dieser Prüfung – eine
            // zweite Kopie angelegt. Das ist gelegentlich gewollt, etwa um
            // eine Variante unter neuem Namen zu bearbeiten.
            if AppSettingsStore.shared.data.library.skipDuplicatesOnImport,
               FileSystemService.shared.isInsideMediaFolder(sourceURL) {
                duplicateCount += 1
                continue
            }

            guard let fileName = await FileSystemService.shared.copyMediaFile(sourceURL: sourceURL) else {
                continue
            }

            let title = sourceURL.deletingPathExtension().lastPathComponent
            imported.append(MediaFile(title: title, fileName: fileName))
        }

        guard !imported.isEmpty else {
            return MediaImportResult(imported: [], duplicateCount: duplicateCount)
        }

        await MainActor.run {
            library.mediaAssets.append(contentsOf: imported)
        }

        return MediaImportResult(imported: imported, duplicateCount: duplicateCount)
    }

    // MARK: - Löschen (Musik/Soundeffekte/Medien)
    //
    // NEU: Entfernt sowohl den Modell-Eintrag als auch die physische
    // Datei (über `FileSystemService`) – analog zum bestehenden
    // `deletePinboardImage`-Muster in `ProjectManager`. Läuft aktuell
    // gerade der zu löschende Track, wird die Wiedergabe zuerst gestoppt
    // (sonst würde `AudioPlaybackService` versuchen, von einer bereits
    // gelöschten Datei weiterzulesen).

    /// Löscht MEHRERE Musik-/Soundeffekt-Dateien als EINEN Schritt.
    ///
    /// ⚠️ WARUM ALS EINE AKTION UND NICHT IN EINER SCHLEIFE: Bei einer
    /// Mehrfachauswahl soll EIN ⌘Z die ganze Auswahl zurückholen – nicht pro
    /// Datei eines. Läge hier eine Schleife über die Einzel-Löschung, wären es
    /// N Schritte: Der Nutzer drückte ⌘Z einmal und bekäme eine Datei zurück,
    /// ohne zu verstehen, warum.
    ///
    /// ⚠️ DAS MODELL MACHT `UndoService` SELBST: Die Zuweisung an `library`
    /// weiter unten löst `didSet` aus, und dort wird der Stand davor/danach
    /// gemerkt. Hier steht deshalb NUR noch der Teil, der auf der Platte
    /// passiert: der Papierkorb.
    func deleteSoundFiles(ids: [UUID], category: SoundFileCategory) {
        let idSet = Set(ids)
        guard !idSet.isEmpty else { return }

        let before = soundFiles(category: category)
        let removed = before.filter { idSet.contains($0.id) }
        guard !removed.isEmpty else { return }

        // Läuft gerade einer der zu löschenden Tracks, muss die Wiedergabe
        // zuerst aufhören – sonst würde sie von einer Datei weiterlesen, die
        // im Papierkorb liegt.
        if let playing = AudioPlaybackService.shared.currentlyPlayingID, idSet.contains(playing) {
            AudioPlaybackService.shared.stop()
        }

        UndoService.shared.describe(Self.deletionTitle(count: removed.count))

        // Die Dateien in den Papierkorb – und merken, WO sie gelandet sind
        // (der Ort lässt sich später nicht mehr ableiten, siehe `trashing`).
        var trashed: [FileSystemService.TrashedFile] = []
        for file in removed {
            if let record = FileSystemService.shared.trashSoundFile(fileName: file.fileName, category: category) {
                trashed.append(record)
            }
        }

        // Der Rückweg für die Dateien. Die Namen, die dabei tatsächlich
        // herauskommen, landen in `restoredNames`, damit sie nach dem
        // Modell-Zurückschreiben nachgezogen werden können.
        var restoredNames: [UUID: String] = [:]
        UndoService.shared.attachFileUndo(undo: {
            var missing: [String] = []
            for file in removed {
                // Kein Papierkorb-Eintrag = die Datei war beim Löschen schon
                // nicht mehr da; es gibt nichts zurückzuholen.
                guard let record = trashed.first(where: { $0.originalFileName == file.fileName }) else { continue }
                guard let finalURL = FileSystemService.shared.restoreFromTrash(record) else {
                    missing.append(file.title)
                    continue
                }
                restoredNames[file.id] = finalURL.lastPathComponent
            }
            return missing.isEmpty ? .done : .partial(Self.missingFilesDescription(missing))
        }, redo: { [weak self] in
            // ⚠️ WIEDERHOLEN = DIE AKTION NOCH EINMAL AUSFÜHREN: Beim zweiten
            // Löschen landen die Dateien unter NEUEN Namen im Papierkorb – und
            // genau die braucht der nächste ⌘Z-Schritt. Der Aufruf meldet sich
            // dabei selbst wieder als frischer Schritt an.
            guard let self else { return .failed("Die Bibliothek ist nicht mehr erreichbar.") }
            self.deleteSoundFiles(ids: ids, category: category)
            return .done
        }, patchAfterUndo: { [weak self] in
            // ⚠️ NACH dem Modell: Kam eine Datei unter einem anderen Namen
            // zurück (der alte Platz war belegt), setzt das Modell aus dem
            // gemerkten Stand den ALTEN Namen ein – hier wird der echte
            // eingetragen, sonst zeigte der Eintrag ins Leere.
            guard let self else { return }
            for file in removed {
                guard let name = restoredNames[file.id] else { continue }
                self.setSoundFileName(id: file.id, category: category, fileName: name)
            }
        })

        setSoundFiles(before.filter { !idSet.contains($0.id) }, category: category)
        UndoService.shared.noteDeletion(count: removed.count, restorable: true)
    }

    /// Die Einzel-Löschung bleibt bestehen und läuft über denselben Weg –
    /// damit ein Löschen aus dem Zeilenmenü genau dasselbe bewirkt (und
    /// dieselbe Rücknahme hat) wie ⌘⌫.
    func deleteSoundFile(id: UUID, category: SoundFileCategory) {
        deleteSoundFiles(ids: [id], category: category)
    }

    /// Analog zu `deleteSoundFiles` – für den „Medien"-Tab.
    func deleteMediaFiles(ids: [UUID]) {
        let idSet = Set(ids)
        guard !idSet.isEmpty else { return }

        let before = library.mediaAssets
        let removed = before.filter { idSet.contains($0.id) }
        guard !removed.isEmpty else { return }

        UndoService.shared.describe(Self.deletionTitle(count: removed.count))

        var trashed: [FileSystemService.TrashedFile] = []
        for file in removed {
            if let record = FileSystemService.shared.trashMediaFile(fileName: file.fileName) {
                trashed.append(record)
            }
        }

        var restoredNames: [UUID: String] = [:]
        UndoService.shared.attachFileUndo(undo: {
            var missing: [String] = []
            for file in removed {
                guard let record = trashed.first(where: { $0.originalFileName == file.fileName }) else { continue }
                guard let finalURL = FileSystemService.shared.restoreFromTrash(record) else {
                    missing.append(file.title)
                    continue
                }
                restoredNames[file.id] = finalURL.lastPathComponent
            }
            return missing.isEmpty ? .done : .partial(Self.missingFilesDescription(missing))
        }, redo: { [weak self] in
            // Siehe `deleteSoundFiles`: erneut ausführen, damit die neuen
            // Papierkorb-Orte festgehalten werden.
            guard let self else { return .failed("Die Bibliothek ist nicht mehr erreichbar.") }
            self.deleteMediaFiles(ids: ids)
            return .done
        }, patchAfterUndo: { [weak self] in
            guard let self else { return }
            for file in removed {
                guard let name = restoredNames[file.id] else { continue }
                self.setMediaFileName(id: file.id, fileName: name)
            }
        })

        library.mediaAssets = before.filter { !idSet.contains($0.id) }
        UndoService.shared.noteDeletion(count: removed.count, restorable: true)
    }

    func deleteMediaFile(id: UUID) {
        deleteMediaFiles(ids: [id])
    }

    // MARK: - Rücknahme-Helfer

    /// Ein Dateischritt, der rückwärts wiederholt werden kann.
    private struct FileRename {
        /// Wo die Datei JETZT liegt (nach dem Umbenennen).
        let newURL: URL
        /// Wie sie vorher hieß – MIT Endung.
        let oldName: String
    }

    /// Nimmt ein Umbenennen auf Dateiebene zurück.
    ///
    /// RÜCKGABE: der Name, den die Datei danach trägt – oder `nil`, wenn es
    /// nicht ging (Datei verschwunden, Rechte). Der Name kann vom alten
    /// abweichen, wenn dieser inzwischen belegt ist; `FileSystemService.
    /// renameFile` weicht dann auf „… (2)" aus, statt zu überschreiben.
    private func undoFileRename(_ rename: FileRename) -> String? {
        guard let target = FileSystemService.shared.renameFile(at: rename.newURL, newBaseName: rename.oldName) else {
            return nil
        }
        return target.lastPathComponent
    }

    /// Meldet den DATEI-Teil eines Umbenennens einer Sounddatei an – das Modell
    /// schreibt `UndoService` selbst (siehe `library.didSet`).
    private func registerRenameUndo(
        title: String,
        before: SoundFile,
        fileRename: FileRename?,
        newTitle: String,
        category: SoundFileCategory
    ) {
        UndoService.shared.describe(title)
        // Ohne Dateibewegung gibt es nichts weiter zu tun (z. B. wenn die Datei
        // gar nicht mehr da war und nur der Titel geändert wurde).
        guard let fileRename else { return }

        var restoredName: String?
        UndoService.shared.attachFileUndo(undo: { [weak self] in
            guard let self else { return .failed("Die Bibliothek ist nicht mehr erreichbar.") }
            guard let name = self.undoFileRename(fileRename) else {
                // ⚠️ DATEI NICHT ZURÜCKBENANNT = MODELL NICHT ZURÜCKSCHREIBEN:
                // Sonst zeigte der Eintrag auf einen Dateinamen, den es nicht
                // gibt.
                return .failed("Die Datei ließ sich nicht zurückbenennen – der Eintrag bleibt daher, wie er ist.")
            }
            restoredName = name
            if name != fileRename.oldName {
                return .partial("Der alte Name war inzwischen belegt – die Datei heißt jetzt „\(name)" + "“.")
            }
            return .done
        }, redo: { [weak self] in
            // ⚠️ WIEDERHOLEN = ERNEUT UMBENENNEN, nicht den gemerkten Namen
            // einsetzen: Nur der echte Lauf meldet sich als frischer Schritt an
            // (mit dem dann tatsächlich gültigen Dateinamen) und hält den
            // Wiederholen-Stapel in Ordnung.
            guard let self else { return .failed("Die Bibliothek ist nicht mehr erreichbar.") }
            guard self.renameSoundFile(id: before.id, category: category, newTitle: newTitle) != nil else {
                return .failed("Die Datei ließ sich nicht erneut umbenennen.")
            }
            return .done
        }, patchAfterUndo: { [weak self] in
            // ⚠️ NACH dem Modell: Kam die Datei unter einem anderen Namen
            // zurück (der alte Platz war belegt), dann hat das Zurückschreiben
            // gerade den ALTEN Namen eingesetzt – hier wird der echte
            // eingetragen.
            guard let self, let name = restoredName, name != before.fileName else { return }
            self.setSoundFileName(id: before.id, category: category, fileName: name)
        })
    }

    /// Dasselbe für eine Mediendatei.
    private func registerRenameUndo(
        title: String,
        before: MediaFile,
        fileRename: FileRename?,
        newTitle: String
    ) {
        UndoService.shared.describe(title)
        guard let fileRename else { return }

        var restoredName: String?
        UndoService.shared.attachFileUndo(undo: { [weak self] in
            guard let self else { return .failed("Die Bibliothek ist nicht mehr erreichbar.") }
            guard let name = self.undoFileRename(fileRename) else {
                return .failed("Die Datei ließ sich nicht zurückbenennen – der Eintrag bleibt daher, wie er ist.")
            }
            restoredName = name
            if name != fileRename.oldName {
                return .partial("Der alte Name war inzwischen belegt – die Datei heißt jetzt „\(name)" + "“.")
            }
            return .done
        }, redo: { [weak self] in
            guard let self else { return .failed("Die Bibliothek ist nicht mehr erreichbar.") }
            guard self.renameMediaFile(id: before.id, newTitle: newTitle) != nil else {
                return .failed("Die Datei ließ sich nicht erneut umbenennen.")
            }
            return .done
        }, patchAfterUndo: { [weak self] in
            guard let self, let name = restoredName, name != before.fileName else { return }
            self.setMediaFileName(id: before.id, fileName: name)
        })
    }

    /// Zieht NUR den Dateinamen eines Eintrags nach.
    ///
    /// ⚠️ WOFÜR: Beim Rückgängigmachen kann eine Datei unter einem ANDEREN
    /// Namen zurückkommen (der alte Platz war belegt) oder beim Umbenennen
    /// einen anderen bekommen haben. Der gemerkte Modellstand kennt nur den
    /// alten – ohne diese Korrektur zeigte der Eintrag auf eine Datei, die es
    /// so nicht gibt. Der Aufruf passiert während der Rücknahme und wird
    /// deshalb nicht erneut aufgezeichnet.
    private func setSoundFileName(id: UUID, category: SoundFileCategory, fileName: String) {
        withSoundFile(id: id, category: category) { $0.fileName = fileName }
    }

    private func setMediaFileName(id: UUID, fileName: String) {
        withMediaFile(id: id) { $0.fileName = fileName }
    }

    /// EINE Formulierung für die Titel der Bibliothek-Schritte, damit sie im
    /// Hinweis unten rechts nicht je Bereich anders klingt.
    private static func deletionTitle(count: Int) -> String {
        count == 1 ? "Löschen (1 Datei)" : "Löschen (\(count) Dateien)"
    }

    private static func renameTitle(name: String, count: Int) -> String {
        count == 1 ? "Umbenennen „\(name)" + "“" : "Umbenennen (\(count) Dateien)"
    }

    private static func metadataTitle(count: Int) -> String {
        count == 1 ? "Metadaten ändern" : "Metadaten ändern (\(count) Dateien)"
    }

    /// „2 Dateien nicht zurückgeholt (nicht mehr im Papierkorb): a, b".
    ///
    /// ⚠️ BEWUSST SO FORMULIERT: Der EINTRAG kommt in jedem Fall zurück – es
    /// fehlt nur die Datei. Die andere Formulierung („nicht rückgängig
    /// gemacht") würde fälschlich behaupten, es sei gar nichts passiert.
    private static func missingFilesDescription(_ titles: [String]) -> String {
        let listed = titles.prefix(3).joined(separator: ", ")
        let more = titles.count > 3 ? " und \(titles.count - 3) weitere" : ""
        let what = titles.count == 1 ? "1 Datei" : "\(titles.count) Dateien"
        return "\(what) nicht aus dem Papierkorb zurückgeholt (dort nicht mehr vorhanden): \(listed)\(more)"
    }

    /// Der Bestand einer Kategorie (Musik oder Soundeffekte).
    private func soundFiles(category: SoundFileCategory) -> [SoundFile] {
        switch category {
        case .music: return library.musicFiles
        case .soundEffect: return library.soundEffectFiles
        }
    }

    private func setSoundFiles(_ files: [SoundFile], category: SoundFileCategory) {
        switch category {
        case .music: library.musicFiles = files
        case .soundEffect: library.soundEffectFiles = files
        }
    }

    // MARK: - Metadaten bearbeiten (Musik/Soundeffekte/Medien)

    /// Aktualisiert die Metadaten eines Musik-/Soundeffekt-Tracks (siehe
    /// SoundFileMetadataEditorView). `title` ist optional, damit derselbe
    /// Aufruf auch rein für Genre/Stimmung/Tonart/BPM genutzt werden kann,
    /// ohne den Titel anzufassen; ein leerer/nur-Leerzeichen-Titel wird
    /// ignoriert statt den bisherigen Titel zu löschen.
    ///
    /// GEÄNDERT (Titel/Artist-Trennung): NEUER `artist`-Parameter – anders
    /// als `title` darf `artist` explizit auf `nil`/leer gesetzt werden
    /// (der Nutzer entfernt den Interpreten wieder), daher hier KEIN
    /// "ignorieren, wenn leer"-Verhalten wie beim Titel, sondern immer der
    /// übergebene Wert 1:1 übernommen.
    /// GEÄNDERT (YouTube-Copyright-Badge): NEUER `isCopyrighted`-Parameter
    /// – analog zu `artist` immer 1:1 übernommen (kein "ignorieren, wenn
    /// leer"-Verhalten wie beim Titel), da ein Bool nicht "leer" sein
    /// kann. Default `true`, damit bestehende Aufrufer (falls es je
    /// welche außerhalb des Editors geben sollte) den Haken nicht
    /// versehentlich entfernen.
    /// ⚠️ NUR NOCH FÜR EINZELFÄLLE: Seit 2026-09-30 läuft das Bearbeiten über
    /// `updateSoundFiles(ids:category:change:)`, das zusätzlich ausdrücken
    /// kann, dass ein Feld NICHT angefasst werden soll. Diese Funktion hier
    /// schreibt IMMER alle Felder – wer nur das Copyright umschalten will,
    /// würde damit Titel/Artist/Genre platt machen. Deshalb nicht dafür
    /// verwenden.
    func updateSoundFileMetadata(
        id: UUID,
        category: SoundFileCategory,
        title: String? = nil,
        artist: String? = nil,
        genres: [String] = [],
        moods: [String] = [],
        key: String? = nil,
        bpm: Int? = nil,
        isCopyrighted: Bool = true
    ) {
        withSoundFile(id: id, category: category) { file in
            if let title {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { file.title = trimmed }
            }
            file.artist = artist
            file.genres = genres
            file.moods = moods
            file.key = key
            file.bpm = bpm
            file.isCopyrighted = isCopyrighted
        }
    }

    /// GEÄNDERT (2026-09-30): Benennt Titel UND die physische Datei um –
    /// exakt dasselbe Muster wie `renameMediaFile`.
    ///
    /// - `newTitle` darf die Endung enthalten (so übergibt es das
    ///   Mehrfach-Umbenennen, siehe `MultiRenamePlanner`). Für den TITEL wird
    ///   sie dann abgeschnitten, für den DATEINAMEN bleibt sie erhalten.
    /// - Ist die Datei nicht (mehr) vorhanden, wird wie bisher nur der Titel
    ///   gesetzt – es gibt dann nichts umzubenennen.
    /// NEU (Mehrfachauswahl, 2026-09-30): Wendet eine Änderung auf MEHRERE
    /// Sounddateien an – die Grundlage des Gemischt-Prinzips.
    ///
    /// ⚠️ DER PUNKT IST DAS WEGLASSEN: Felder, die im `change` `.unchanged`
    /// sind, werden bei KEINEM Eintrag angefasst. Dadurch bleibt bei
    /// gemischten Werten stehen, was jeder Eintrag vorher hatte, und beim
    /// Umschalten des Copyrights (dem häufigsten Fall) ändern sich die
    /// übrigen Felder nicht mit.
    func updateSoundFiles(ids: [UUID], category: SoundFileCategory, change: SoundFileChange) {
        guard !change.isEmpty else { return }

        // Der Titel für den Stapel. Ob überhaupt etwas passiert ist, entscheidet
        // die Aufzeichnung selbst (siehe `library.didSet`) – ein „OK" ohne
        // Änderung erzeugt keinen Schritt.
        let idSet = Set(ids)
        let affected = soundFiles(category: category).filter { idSet.contains($0.id) }
        guard !affected.isEmpty else { return }
        UndoService.shared.describe(Self.metadataTitle(count: affected.count))

        for id in ids {
            withSoundFile(id: id, category: category) { entry in
                if let value = change.title.appliedValue { entry.title = value }
                if change.artist.isSet { entry.artist = change.artist.appliedValue ?? nil }
                if let value = change.genres.appliedValue { entry.genres = value }
                if let value = change.moods.appliedValue { entry.moods = value }
                if change.key.isSet { entry.key = change.key.appliedValue ?? nil }
                if change.bpm.isSet { entry.bpm = change.bpm.appliedValue ?? nil }
                if let value = change.isCopyrighted.appliedValue { entry.isCopyrighted = value }
            }
        }
    }

    @discardableResult
    func renameSoundFile(id: UUID, category: SoundFileCategory, newTitle: String) -> String? {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let existing = soundFile(id: id, category: category) else { return nil }

        let extensionOfFile = (existing.fileName as NSString).pathExtension
        var displayTitle = trimmed
        if !extensionOfFile.isEmpty,
           trimmed.lowercased().hasSuffix("." + extensionOfFile.lowercased()) {
            displayTitle = String(trimmed.dropLast(extensionOfFile.count + 1))
        }
        guard !displayTitle.isEmpty else { return nil }

        // Erst die Datei, dann das Modell.
        let oldURL = FileSystemService.shared.soundFileURL(fileName: existing.fileName, category: category)
        var fileRename: FileRename?
        if let newURL = FileSystemService.shared.renameFile(at: oldURL, newBaseName: trimmed) {
            if newURL.lastPathComponent != existing.fileName {
                fileRename = FileRename(newURL: newURL, oldName: existing.fileName)
            }
            withSoundFile(id: id, category: category) { entry in
                entry.title = displayTitle
                // ⚠️ `fileName` MUSS mitziehen: Aus ihm wird die Datei-URL
                // aufgelöst (Wiedergabe, Waveform, Löschen, Finder).
                entry.fileName = newURL.lastPathComponent
            }
        } else {
            withSoundFile(id: id, category: category) { $0.title = displayTitle }
        }

        // NEU (⌘Z, 2026-10-02): Den Datei-Teil anmelden. Den Titel setzt
        // `registerRenameUndo` selbst.
        if let after = soundFile(id: id, category: category), after != existing {
            registerRenameUndo(
                title: Self.renameTitle(name: existing.title, count: 1),
                before: existing,
                fileRename: fileRename,
                newTitle: trimmed,
                category: category
            )
        }
        return displayTitle
    }

    /// Das gespeicherte `SoundFile` zu einer ID (oder `nil`).
    private func soundFile(id: UUID, category: SoundFileCategory) -> SoundFile? {
        switch category {
        case .music:
            return library.musicFiles.first { $0.id == id }
        case .soundEffect:
            return library.soundEffectFiles.first { $0.id == id }
        }
    }

    /// NEU: Wird vom WaveformGenerator (Phase 6) nach der einmaligen
    /// Berechnung aufgerufen, um das Ergebnis dauerhaft im Modell zu
    /// cachen, damit `SoundFile.waveformPeaks` beim nächsten App-Start
    /// nicht erneut berechnet werden muss.
    /// NEU (Zuschnitt-Editor): Nach dem ÜBERSCHREIBEN einer Audiodatei den
    /// Bibliothekseintrag geradeziehen.
    ///
    /// ⚠️ WARUM DAS NÖTIG IST: Aus `fileName` wird die Datei-URL aufgelöst
    /// (Wiedergabe, Wellenform, Löschen, „Im Finder anzeigen"). Nach dem
    /// Zuschnitt ist die Datei kürzer, heißt eventuell anders und hat einen
    /// anderen Inhalt – Dauer, Wellenform und Inhalts-Hash müssen deshalb
    /// neu ermittelt werden, sonst zeigt die Liste die alte Länge und der
    /// Duplikat-Abgleich beim nächsten Import greift ins Leere.
    func refreshSoundFileAfterRewrite(id: UUID, category: SoundFileCategory, fileName: String, fileURL: URL) async {
        // ⚠️ DER HASH ZUERST UND AUSSERHALB DES `withoutRecording`-BLOCKS
        // (2026-10-02): Er liest die komplette (frisch geschriebene) Datei.
        // Innerhalb des Blocks ging das nicht, weil der synchron ist – und
        // auf dem MainActor würde die Oberfläche genau nach dem Zuschnitt
        // noch einmal für die Dauer des Hashs stehen bleiben.
        let newHash = await FileSystemService.shared.contentHash(of: fileURL)

        // ⚠️ NICHT AUFZEICHNEN: Das ist die Folge des Zuschnitts, keine eigene
        // Entscheidung. Eine Rücknahme würde hier die Dauer auf den alten Wert
        // setzen, obwohl die Datei die neue Länge hat – eine Angabe, die
        // nachweislich falsch wäre.
        UndoService.shared.withoutRecording {
            withSoundFile(id: id, category: category) { entry in
                entry.fileName = fileName
                entry.duration = nil
                entry.waveformPeaks = nil
                entry.contentHash = newHash
            }
        }
        generateWaveformAndDuration(for: id, category: category, fileURL: fileURL)
    }

    func setWaveformPeaks(_ peaks: [Float], for id: UUID, category: SoundFileCategory) {
        // ⚠️ ABGELEITETE DATEN – werden NICHT aufgezeichnet: Eine Wellenform
        // wird berechnet, nicht entschieden. Ein ⌘Z soll nicht die Wellenform
        // einer Datei zurücknehmen (siehe `UndoService.withoutRecording`).
        UndoService.shared.withoutRecording {
            withSoundFile(id: id, category: category) { $0.waveformPeaks = peaks }
        }
    }

    /// NEU: Wird beim Import (Phase 5) einmalig mit der aus der
    /// Audiodatei ermittelten Dauer aufgerufen (siehe Feature-Plan,
    /// Phase 6 – Dauer wird zusammen mit den Waveform-Peaks gecacht).
    func setDuration(_ duration: TimeInterval, for id: UUID, category: SoundFileCategory) {
        // Wie `setWaveformPeaks`: abgeleiteter Wert, kein Rückgängig-Schritt.
        UndoService.shared.withoutRecording {
            withSoundFile(id: id, category: category) { $0.duration = duration }
        }
    }

    /// GEÄNDERT (2026-09-30): Benennt Titel UND die physische Datei um.
    ///
    /// ⚠️ WARUM: Bis hierher wurde nur `title` geändert – die Datei im
    /// Media-Ordner (bzw. im Musik-/Soundeffekt-Unterordner) behielt ihren
    /// Namen. Im Projektbereich ist die Regel längst die umgekehrte; zwei
    /// verschiedene Bedeutungen von „Umbenennen“ sind eine Fehlerquelle.
    ///
    /// - `newTitle` darf die Endung enthalten – das Mehrfach-Umbenennen
    ///   übergibt sie bewusst (siehe `MultiRenamePlanner`). Für den TITEL
    ///   wird sie dann abgeschnitten, denn die Bibliothek zeigt Titel ohne
    ///   Endung; für den DATEINAMEN bleibt sie erhalten.
    /// - Ist die Datei nicht (mehr) vorhanden oder lässt sie sich nicht
    ///   bewegen, wird wie bisher nur der Titel gesetzt – es gibt dann nichts
    ///   umzubenennen.
    @discardableResult
    func renameMediaFile(id: UUID, newTitle: String) -> String? {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let file = library.mediaAssets.first(where: { $0.id == id }) else { return nil }

        let extensionOfFile = (file.fileName as NSString).pathExtension
        var displayTitle = trimmed
        if !extensionOfFile.isEmpty,
           trimmed.lowercased().hasSuffix("." + extensionOfFile.lowercased()) {
            displayTitle = String(trimmed.dropLast(extensionOfFile.count + 1))
        }
        guard !displayTitle.isEmpty else { return nil }

        // Erst die Datei, dann das Modell (gleiches Muster wie
        // `ProjectManager.renameAsset`): Geht das Bewegen schief, bleibt der
        // Eintrag unverändert – statt eines Titels, der auf nichts zeigt.
        let oldURL = FileSystemService.shared.mediaFileURL(fileName: file.fileName)
        var fileRename: FileRename?
        if let newURL = FileSystemService.shared.renameFile(at: oldURL, newBaseName: trimmed) {
            if newURL.lastPathComponent != file.fileName {
                fileRename = FileRename(newURL: newURL, oldName: file.fileName)
            }
            withMediaFile(id: id) { entry in
                entry.title = displayTitle
                // ⚠️ `fileName` MUSS mitziehen: Aus ihm wird die Datei-URL
                // aufgelöst (Vorschau, Scrubben, Löschen, „Im Finder zeigen“).
                entry.fileName = newURL.lastPathComponent
            }
        } else {
            withMediaFile(id: id) { $0.title = displayTitle }
        }

        // NEU (⌘Z): gleicher Weg wie bei den Sounddateien.
        if let after = library.mediaAssets.first(where: { $0.id == id }), after != file {
            registerRenameUndo(
                title: Self.renameTitle(name: file.title, count: 1),
                before: file,
                fileRename: fileRename,
                newTitle: trimmed
            )
        }
        return displayTitle
    }

    /// NEU (Mehrfachauswahl, 2026-09-30): Wendet eine Änderung auf MEHRERE
    /// Mediendateien an – Grundlage des Gemischt-Prinzips, exakt wie
    /// `updateSoundFiles`.
    ///
    /// Felder, die im `change` `.unchanged` sind, werden bei KEINEM Eintrag
    /// angefasst.
    func updateMediaFiles(ids: [UUID], change: MediaFileChange) {
        guard !change.isEmpty else { return }

        // Der Titel für den Stapel – siehe `updateSoundFiles`.
        let idSet = Set(ids)
        let affected = library.mediaAssets.filter { idSet.contains($0.id) }
        guard !affected.isEmpty else { return }
        UndoService.shared.describe(Self.metadataTitle(count: affected.count))

        for id in ids {
            withMediaFile(id: id) { entry in
                if let value = change.title.appliedValue { entry.title = value }
                if let value = change.category.appliedValue { entry.category = value }
            }
        }
    }

    /// NEU (Medien-Überarbeitung, 2026-10-02): Legt Dateien in ein Ablagefach
    /// (siehe `MediaCategory`).
    ///
    /// Diesen einen Weg nehmen ALLE drei Arten der Zuordnung: das Ziehen auf
    /// ein Fach in der Leiste, das Auswählen im Bearbeiten-Blatt und der
    /// Untermenü-Eintrag in der Kachel.
    ///
    /// ⚠️ EIN Aufruf für die ganze Auswahl, keine Schleife im Aufrufer: Nur so
    /// ist „5 Dateien nach Memes" EIN Schritt zum Rückgängigmachen.
    /// Aufgezeichnet wird automatisch beim Schreiben von `library` (siehe
    /// `library.didSet`), der Titel hier ist nur die Erklärung dafür.
    func setMediaCategory(ids: [UUID], category: MediaCategory) {
        let idSet = Set(ids)
        // ⚠️ Nur die, bei denen sich wirklich etwas ändert: Sonst entstünde
        // für ein Fach, in dem die Datei schon liegt, ein LEERER
        // Rückgängig-Schritt, der den Stapel verstopft und die
        // Wiederholen-Kette verwirft.
        let changed = library.mediaAssets.filter { idSet.contains($0.id) && $0.category != category }
        guard !changed.isEmpty else { return }

        UndoService.shared.describe(
            changed.count == 1
                ? "Kategorie: \(category.title)"
                : "Kategorie (\(changed.count) Dateien): \(category.title)"
        )
        for id in changed.map(\.id) {
            withMediaFile(id: id) { $0.category = category }
        }
    }

    // MARK: - Waveform-Nachberechnung (siehe SoundFileRowView, Phase 11)

    /// NEU: Wird von `SoundFileRowView` beim ERSTEN Anzeigen einer Zeile
    /// aufgerufen, falls `waveformPeaks == nil` ist (z.B. weil die
    /// Berechnung beim Import fehlgeschlagen oder abgebrochen wurde,
    /// siehe Feature-Plan Phase 6). Fasst dieselbe Logik wie beim Import
    /// zusammen, damit die Row-View nicht selbst wissen muss, wie der
    /// Dateipfad aufgelöst wird.
    func regenerateWaveformIfNeeded(for soundFile: SoundFile) {
        guard soundFile.waveformPeaks == nil else { return }
        // BUGFIX/PERF: Ohne diesen Guard startete `SoundFileRowView.onAppear`
        // (feuert bei jedem erneuten Einblenden der Zeile – Scrollen, Suche,
        // Filterwechsel) während einer noch laufenden Berechnung immer
        // wieder NEUE, parallele Dekodier-Tasks für dieselbe Datei, weil
        // `waveformPeaks` bis zum ersten Chunk noch `nil` ist. Bei einer
        // dauerhaft unlesbaren Datei (z. B. Media-Ordner nicht verfügbar)
        // blieb `waveformPeaks` für immer `nil` → Endlos-Kette neuer Tasks.
        guard waveformGenerationInFlight.insert(soundFile.id).inserted else { return }
        let fileURL = FileSystemService.shared.soundFileURL(fileName: soundFile.fileName, category: soundFile.category)
        generateWaveformAndDuration(for: soundFile.id, category: soundFile.category, fileURL: fileURL)
    }

    /// NEU (Bugfix/Performance): IDs von Tracks, für die GERADE eine
    /// Waveform-Berechnung läuft – siehe `regenerateWaveformIfNeeded`.
    private var waveformGenerationInFlight: Set<UUID> = []

    /// GEÄNDERT (Vorspulen während des Ladens): `duration` wird jetzt in
    /// einem EIGENEN, unabhängig laufenden Task ermittelt, statt (wie
    /// vorher) erst nach dem kompletten Abschluss der Peak-Berechnung
    /// ausgewertet zu werden. `WaveformGenerator.duration(of:)` liest nur
    /// die Datei-Header-Info (Sample-Rate/Länge) statt den kompletten
    /// Ton zu dekodieren wie `generatePeaksProgressively` – ist also in
    /// aller Regel deutlich schneller fertig und wird SOFORT bei
    /// Vorliegen im Modell gespeichert (`setDuration`), unabhängig davon,
    /// wie weit die Waveform-Berechnung nebenher fortgeschritten ist.
    ///
    /// Grund: `SoundFileRowView`/`WaveformView` berechnen die
    /// Vorspul-Position beim Klick als `fraction * (file.duration ?? 0)`
    /// – solange `duration` `nil` war (vorher: bis die komplette
    /// Waveform fertig berechnet war), landete ein Klick IMMER auf
    /// Position 0, egal wo geklickt wurde. Mit der sofortigen Dauer steht
    /// diese i.d.R. schon bereit, bevor auch nur ein einziger
    /// Waveform-Balken gezeichnet ist – ein Klick auf die noch leere/
    /// Platzhalter-Waveform (siehe `WaveformView`, deren Klickbereich
    /// unabhängig von vorhandenen Peaks bereits die volle Breite abdeckt)
    /// spult dadurch schon korrekt vor, GENAU als wäre die Waveform schon
    /// vollständig da.
    private func generateWaveformAndDuration(for id: UUID, category: SoundFileCategory, fileURL: URL) {
        Task {
            if let resolvedDuration = await WaveformGenerator.duration(of: fileURL) {
                await MainActor.run {
                    self.setDuration(resolvedDuration, for: id, category: category)
                }
            }
        }

        Task {
            await WaveformGenerator.generatePeaksProgressively(from: fileURL) { partialPeaks in
                await MainActor.run {
                    self.setWaveformPeaks(partialPeaks, for: id, category: category)
                }
            }
            // Guard wieder freigeben, sobald die Berechnung durch ist
            // (Erfolg ODER Fehlerabbruch) – No-Op, wenn dieser Aufruf nicht
            // über `regenerateWaveformIfNeeded` kam (z. B. beim Import).
            await MainActor.run {
                // ⚠️ `_ =`: `Set.remove` gibt das entfernte Element zurück; ohne
                // das warnt der Compiler über ein ungenutztes Ergebnis.
                _ = self.waveformGenerationInFlight.remove(id)
            }
        }
    }

    // MARK: - Private Hilfsfunktionen
    //
    // NEU: Kapseln das wiederkehrende "Index suchen, per `inout` mutieren"
    // -Muster, das im restlichen Projekt (siehe ProjectManager) an jeder
    // Mutations-Methode einzeln ausgeschrieben wird. Die Mutation über
    // `&library.musicFiles[index]` löst denselben `didSet` auf `library`
    // aus wie eine direkte Neuzuweisung – exakt dasselbe Verhalten, das
    // ProjectManager z.B. bei `clients[index].tags.remove(...)` bereits
    // nutzt.
    private func withSoundFile(id: UUID, category: SoundFileCategory, _ mutate: (inout SoundFile) -> Void) {
        switch category {
        case .music:
            guard let index = library.musicFiles.firstIndex(where: { $0.id == id }) else { return }
            mutate(&library.musicFiles[index])
        case .soundEffect:
            guard let index = library.soundEffectFiles.firstIndex(where: { $0.id == id }) else { return }
            mutate(&library.soundEffectFiles[index])
        }
    }

    private func withMediaFile(id: UUID, _ mutate: (inout MediaFile) -> Void) {
        guard let index = library.mediaAssets.firstIndex(where: { $0.id == id }) else { return }
        mutate(&library.mediaAssets[index])
    }
}
