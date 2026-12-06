import Foundation

/// NEU (Bibliothek-Feature): Persistenz-Layer für die komplette
/// `MediaLibrary` (Musik/Soundeffekte/Medien), analog zu
/// `ProjectDatabaseStore`, aber deutlich einfacher: Die Bibliothek wird
/// NICHT (wie die Kunden) auf viele Einzeldateien aufgeteilt, sondern als
/// EINE JSON-Datei im selben Datenbank-Root gespeichert
/// (`AppStorageLocations.databaseRootURL`, siehe dort) – sie wächst zwar
/// mit der Zeit, aber nicht in derselben Größenordnung wie "alle Kunden
/// aller Zeiten samt aller Projekte". Eine Aufteilung wie bei den Kunden
/// wäre hier unnötige Komplexität.
///
/// Wie bei `ProjectDatabaseStore`: Schreibvorgänge sind debounced (siehe
/// `MediaLibraryManager.scheduleDebouncedSave`) und laufen komplett über
/// diesen Actor im Hintergrund; vor jedem Schreiben wird mit dem zuletzt
/// gespeicherten Stand (Byte-Vergleich) verglichen – eine tatsächlich
/// UNVERÄNDERTE Bibliothek wird nicht neu auf die Platte geschrieben.
actor MediaLibraryStore {

    private static var fileURL: URL {
        AppStorageLocations.databaseRootURL.appendingPathComponent("media_library.json")
    }

    /// Letzter tatsächlich geschriebener Stand. Actor-isoliert (analog zu
    /// `ProjectDatabaseStore.lastPersistedClientData`), damit – auch wenn
    /// das durch das Debouncing in `MediaLibraryManager` eigentlich gar
    /// nicht vorkommen sollte – niemals zwei Aufrufe gleichzeitig darauf
    /// zugreifen können.
    private var lastPersistedData: Data?

    /// Lädt die Bibliothek synchron beim App-Start, analog zu
    /// `ProjectDatabaseStore.loadAllSynchronously()`. Bewusst `static`
    /// (also automatisch NICHT actor-isoliert – reines Lesen von Platte,
    /// kein gemeinsamer veränderlicher Zustand involviert), damit
    /// `MediaLibraryManager.init()` weiterhin ganz normal synchron
    /// `library` befüllen kann, ohne auf einen Actor-Hop warten zu
    /// müssen. Existiert die Datei noch nicht (erster Start nach dem
    /// Update) oder ist sie beschädigt, wird stillschweigend eine leere
    /// `MediaLibrary()` zurückgegeben – anders als bei
    /// `ProjectDatabaseStore` gibt es hier kein Altformat, das
    /// fälschlich als "leer" missverstanden werden könnte.
    static func loadSynchronously(from sourceURL: URL? = nil) throws -> MediaLibrary {
        let url = sourceURL ?? fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return MediaLibrary() }
        return try JSONDecoder().decode(MediaLibrary.self, from: Data(contentsOf: url))
    }

    func persist(_ library: MediaLibrary) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(library) else { return }

        if lastPersistedData == data {
            return // unverändert -> nichts zu tun
        }

        do {
            try FileManager.default.createDirectory(
                at: Self.fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: Self.fileURL, options: [.atomic])
            lastPersistedData = data
        } catch {
            print("⚠️ Fehler beim Speichern der Bibliothek: \(error)")
        }
    }
}
