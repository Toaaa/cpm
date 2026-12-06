import Foundation

// NEU (Bibliothek-Feature): Unterscheidet, in welchem der beiden
// waveform-fähigen Tabs ("Musik"/"Soundeffekte") ein `SoundFile` angezeigt
// wird UND in welchen Media-Ordner-Unterordner ("Music"/"SoundEffects")
// die zugehörige Datei beim Import kopiert wurde (siehe
// FileSystemService.copySoundFile). Beide Tabs teilen sich dasselbe
// Modell/dieselbe View (SoundLibraryView) – nur dieses Feld unterscheidet
// die beiden Sammlungen in `MediaLibrary`.
enum SoundFileCategory: String, Codable, Hashable {
    case music
    case soundEffect
}

/// NEU (Bibliothek-Feature): Ein einzelner Musik- oder Soundeffekt-Track
/// in der Bibliothek (Tabs "Musik"/"Soundeffekte"), analog zum bereits
/// bestehenden Pinnwand-Bild-Muster (`PinboardImage`): `fileName` ist
/// bewusst NUR der reine Dateiname (nicht der volle Pfad) – der Media
/// Ordner selbst liegt außerhalb der Sandbox und wird erst zur Laufzeit
/// über `BookmarkService.shared.mediaFolderURL` aufgelöst (siehe
/// `FileSystemService.soundFileURL(fileName:category:)`), damit das
/// Modell unabhängig vom konkreten, auf diesem Mac gewählten
/// Media-Ordner-Pfad bleibt.
struct SoundFile: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var fileName: String
    var category: SoundFileCategory

    // Metadaten, die der Nutzer pro Track pflegt (siehe
    // SoundFileMetadataEditorView) und nach denen in SoundLibraryView
    // gefiltert werden kann. Bewusst freitextig (kein festes Vokabular),
    // damit sich neue Genres/Stimmungen/Tonarten einfach durch Eintragen
    // ergeben – die Filter-Chips in SoundLibraryView leiten ihre
    // verfügbaren Werte dynamisch aus den tatsächlich vergebenen Werten
    // ab, statt aus einer fest kodierten Liste.
    //
    // GEÄNDERT: `genre`/`mood` waren bisher je ein einzelner `String?` –
    // jetzt `[String]`, damit ein Track mehrere Genres/Stimmungen tragen
    // kann. Siehe `init(from:)` unten für die Migration alter,
    // bereits gespeicherter Einträge mit dem alten Einzelwert-Format.
    // NEU (Titel/Artist-Trennung): Bisher gab es nur `title` – der zwar
    // unabhängig vom Dateinamen ist (der Nutzer kann ihn jederzeit über
    // `renameSoundFile`/`updateSoundFileMetadata` ändern), aber keinen
    // eigenen Platz für den/die Interpreten hatte. `artist` ist bewusst
    // ein SEPARATES, optionales Feld statt Teil von `title` zu sein –
    // Grundlage für eine schönere, zweizeilige Darstellung in
    // `SoundFileRowView` (Titel groß, Artist klein darunter). `nil`/leer
    // ist der Normalfall: beim Import (siehe
    // `MediaLibraryManager.importSoundFiles`) wird `title` aus dem
    // Dateinamen abgeleitet, `artist` bleibt bewusst frei und muss
    // manuell (oder über die Epidemic-Sound-Übernahme, siehe
    // `SoundFileMetadataEditorView.applyEpidemicResult`) gepflegt werden.
    var artist: String? = nil

    var genres: [String] = []
    var moods: [String] = []
    var key: String? = nil // "Tonart", z.B. "C-Dur", "A-Moll"
    var bpm: Int? = nil

    // NEU (YouTube-Copyright-Badge): Markiert einen Track als
    // urheberrechtlich geschützt (siehe SoundFileMetadataEditorView,
    // Toggle "Urheberrechtlich geschützt") – Grundlage für das
    // Copyright-Icon neben dem Titel in `SoundFileRowView`. Bewusst
    // `true` als Default: die allermeisten importierten Tracks (Musik
    // aus Streaming-/Sample-Bibliotheken) SIND copyrighted, der Haken
    // soll also schon beim Import gesetzt sein, statt dass der Nutzer
    // ihn für jeden Track manuell nachträgt. Gilt bewusst NUR für
    // `SoundFile` (Musik/Soundeffekte) – `MediaFile` (Medien-Tab) bleibt
    // unangetastet, siehe Feature-Plan.
    var isCopyrighted: Bool = true

    // NEU: Wird EINMALIG beim Import ermittelt (siehe WaveformGenerator/
    // AVAudioFile) und hier gecacht – vermeidet, dass die Dauer bei jedem
    // Rendern der Zeile neu aus der Audiodatei gelesen werden muss.
    var duration: TimeInterval? = nil

    // NEU: SHA256-Hash des Dateiinhalts, analog zu
    // `PinboardImage.contentHash` – Grundlage der Import-Deduplizierung
    // (siehe MediaLibraryManager.importSoundFiles/FileSystemService.
    // contentHash). Optional, da theoretisch nicht lesbare Quelldateien
    // ohne Hash importiert werden könnten; die Dedup-Prüfung ignoriert
    // Einträge ohne Hash dann einfach.
    var contentHash: String? = nil

    // NEU: Gecachte, downgesamplete Waveform-Peaks (siehe
    // WaveformGenerator.generatePeaks), typischerweise ~200 Werte im
    // Bereich [0...1]. Wird EINMALIG beim Import berechnet und hier
    // persistiert, damit WaveformView beim Anzeigen nicht jedes Mal die
    // komplette Audiodatei neu dekodieren muss. `nil` bedeutet "noch nicht
    // berechnet" (z.B. weil die Berechnung beim Import fehlgeschlagen
    // ist) – wird beim ersten Anzeigen der Zeile nachträglich einmalig
    // nachgeholt.
    var waveformPeaks: [Float]? = nil

    var dateAdded: Date = Date()

    init(
        id: UUID = UUID(),
        title: String,
        fileName: String,
        category: SoundFileCategory,
        artist: String? = nil,
        genres: [String] = [],
        moods: [String] = [],
        key: String? = nil,
        bpm: Int? = nil,
        isCopyrighted: Bool = true,
        duration: TimeInterval? = nil,
        contentHash: String? = nil,
        waveformPeaks: [Float]? = nil,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.category = category
        self.artist = artist
        self.genres = genres
        self.moods = moods
        self.key = key
        self.bpm = bpm
        self.isCopyrighted = isCopyrighted
        self.duration = duration
        self.contentHash = contentHash
        self.waveformPeaks = waveformPeaks
        self.dateAdded = dateAdded
    }

    // BUGFIX-VORSORGE (gleiches Muster wie überall sonst im Projekt, siehe
    // z.B. Project.init(from:)/Client.init(from:)): Die synthetisierte
    // `Decodable`-Konformität ignoriert `= Default`-Werte bei
    // NICHT-optionalen Properties (hier: `dateAdded`) komplett – fehlt der
    // Key im JSON (z.B. weil ein künftiges Feature-Update ein weiteres
    // Pflichtfeld ergänzt, das in älteren, bereits gespeicherten
    // Bibliotheken noch fehlt), würde `decode(from:)` sonst mit
    // `keyNotFound` scheitern statt den Default zu verwenden. Manueller
    // `init(from:)` mit `decodeIfPresent(...) ?? Default` für jedes Feld,
    // das potenziell aus einer älteren App-Version fehlen könnte.
    /// NEU (Migration Genre/Stimmung: String -> [String]): Alte, bereits
    /// auf der Platte liegende Bibliotheken speichern `genre`/`mood` noch
    /// als einzelnen String statt als `genres`/`moods`-Array. Über diese
    /// zusätzlichen Keys wird beim Fehlen der neuen Array-Keys einmalig
    /// auf das alte Format zurückgefallen.
    private enum LegacyCodingKeys: String, CodingKey {
        case genre
        case mood
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        fileName = try container.decode(String.self, forKey: .fileName)
        category = try container.decode(SoundFileCategory.self, forKey: .category)

        // NEU (Titel/Artist-Trennung): reines `decodeIfPresent` genügt hier
        // (anders als bei `genres`/`moods` oben) – `artist` ist ein
        // komplett NEUES Feld ohne Altformat, das migriert werden müsste.
        // Fehlt der Key (jede vor diesem Feature gespeicherte Bibliothek),
        // wird einfach `nil` verwendet.
        artist = try container.decodeIfPresent(String.self, forKey: .artist)

        if let decodedGenres = try container.decodeIfPresent([String].self, forKey: .genres) {
            genres = decodedGenres
        } else {
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let legacyGenre = try legacyContainer.decodeIfPresent(String.self, forKey: .genre), !legacyGenre.isEmpty {
                genres = [legacyGenre]
            } else {
                genres = []
            }
        }

        if let decodedMoods = try container.decodeIfPresent([String].self, forKey: .moods) {
            moods = decodedMoods
        } else {
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let legacyMood = try legacyContainer.decodeIfPresent(String.self, forKey: .mood), !legacyMood.isEmpty {
                moods = [legacyMood]
            } else {
                moods = []
            }
        }

        key = try container.decodeIfPresent(String.self, forKey: .key)
        bpm = try container.decodeIfPresent(Int.self, forKey: .bpm)
        // NEU (YouTube-Copyright-Badge): Gleiches BUGFIX-VORSORGE-Muster
        // wie bei `dateAdded` unten – fehlt der Key (jede vor diesem
        // Feature gespeicherte Bibliothek), wird `true` verwendet, damit
        // bereits vorhandene Tracks nicht nachträglich fälschlich als
        // "nicht copyrighted" erscheinen.
        isCopyrighted = try container.decodeIfPresent(Bool.self, forKey: .isCopyrighted) ?? true
        duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        contentHash = try container.decodeIfPresent(String.self, forKey: .contentHash)
        waveformPeaks = try container.decodeIfPresent([Float].self, forKey: .waveformPeaks)
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
    }
}

/// NEU (Medien-Überarbeitung, 2026-10-02): Die übergeordneten Ablagefächer
/// des Medien-Tabs.
///
/// ⚠️ WARUM FESTE FÄCHER UND KEINE FREIEN TAGS (wie bei den Sounddateien):
/// In diesem Tab geht es nicht um das Wiederfinden in einem großen,
/// unbekannten Bestand – gesucht wird nach dem BILD. Die Fächer sind deshalb
/// eine kurze, dauerhaft sichtbare Leiste, und ihr eigentlicher Zweck ist,
/// dass man eine Datei einfach DRAUFZIEHT (siehe
/// `MediaAssetsView.handleCategoryDrop`). Freie Tags könnten das nicht
/// leisten: Es gäbe kein festes Ziel, auf das man zielt.
///
/// ⚠️ Die REIHENFOLGE der Cases ist die Reihenfolge in der Leiste.
/// `uncategorized` steht vorn, damit der häufigste Fall (noch nichts
/// einsortiert) und das Zurücknehmen („wieder rausnehmen") immer denselben
/// Platz haben.
enum MediaCategory: String, Codable, CaseIterable, Identifiable, Hashable {
    case uncategorized
    case meme
    case overlay
    case logo
    case intro
    case transition
    case greenscreen
    case animation
    case background
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .uncategorized: return "Ohne Kategorie"
        case .meme: return "Memes"
        case .overlay: return "Overlays"
        case .logo: return "Logos"
        case .intro: return "Intros & Outros"
        case .transition: return "Übergänge"
        case .greenscreen: return "Green Screen"
        case .animation: return "Animationen"
        case .background: return "Hintergründe"
        case .other: return "Sonstiges"
        }
    }

    var symbolName: String {
        switch self {
        case .uncategorized: return "tray"
        case .meme: return "face.smiling"
        case .overlay: return "square.on.square"
        case .logo: return "signature"
        case .intro: return "play.rectangle.on.rectangle"
        case .transition: return "arrow.left.arrow.right"
        case .greenscreen: return "person.crop.rectangle"
        case .animation: return "sparkles"
        case .background: return "photo"
        case .other: return "folder"
        }
    }

    /// Was in dieses Fach gehört – als Tooltip, damit man nicht raten muss.
    var hint: String {
        switch self {
        case .uncategorized: return "Noch keinem Fach zugeordnet."
        case .meme: return "Kurze Clips und Bilder zum Einwerfen."
        case .overlay: return "Lege-Ebenen über dem Bild: Texturen, Staub, Licht, Grafik."
        case .logo: return "Markenzeichen, Wasserzeichen und Schriftzüge."
        case .intro: return "Vorspann und Abspann."
        case .transition: return "Übergänge und Wischer zwischen zwei Einstellungen."
        case .greenscreen: return "Material zum Freistellen vor einfarbigem Hintergrund."
        case .animation: return "Bewegte Grafiken und Animationen."
        case .background: return "Hintergründe, Himmel, Texturen, Standbilder."
        case .other: return "Alles, was in keine der anderen Kisten passt."
        }
    }

    /// Position in der Fächer-Leiste – Grundlage der Sortierung „Nach
    /// Kategorie" (siehe `MediaSortOrder.category`).
    ///
    /// ⚠️ Bewusst über `allCases` und nicht über `rawValue`: Die Rohwerte sind
    /// Namen, alphabetisch sortiert stünde „background" vor „meme" – also
    /// nicht in der Reihenfolge, in der die Fächer in der Leiste stehen.
    var sortIndex: Int {
        MediaCategory.allCases.firstIndex(of: self) ?? 0
    }
}

/// NEU (Bibliothek-Feature): Ein einzelner Eintrag im "Medien"-Tab –
/// anders als `SoundFile` ein BELIEBIGER Dateityp (Bild, Video, Dokument,
/// ...), daher ohne `duration`/`waveformPeaks`.
///
/// GEÄNDERT (Medien-Überarbeitung, 2026-10-02): Die früheren Felder
/// `genres`/`moods`/`key`/`bpm` sind WEGFALLEN. Sie waren nur da, damit die
/// Such-/Filterzeile in allen drei Bibliothek-Tabs gleich aussieht – im
/// Medien-Tab hat sie aber nie jemand sinnvoll ausfüllen können: Ein
/// Greenscreen-Clip hat kein Genre und keinen BPM-Wert. An ihre Stelle tritt
/// `category`, das, wonach in diesem Tab wirklich gesucht wird.
///
/// ⚠️ Bestehende Bibliotheken bleiben lesbar: Alte Einträge haben keinen
/// `category`-Schlüssel und werden auf `.uncategorized` abgebildet; die alten
/// `genres`/`moods`/`key`/`bpm`-Schlüssel im JSON werden beim Dekodieren
/// schlicht ignoriert (siehe `init(from:)`).
struct MediaFile: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var fileName: String

    /// Das Ablagefach (siehe `MediaCategory`) – Grundlage der Fächer-Leiste
    /// im Medien-Tab und des Drag & Drop dorthin.
    var category: MediaCategory = .uncategorized

    var dateAdded: Date = Date()

    init(
        id: UUID = UUID(),
        title: String,
        fileName: String,
        category: MediaCategory = .uncategorized,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.category = category
        self.dateAdded = dateAdded
    }

    /// Gleiches BUGFIX-VORSORGE-Muster wie überall sonst im Projekt: Ein
    /// manueller `init(from:)`, damit ein FEHLENDER Schlüssel aus einer
    /// älteren Bibliothek nicht das Laden der ganzen Bibliothek verhindert.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        fileName = try container.decode(String.self, forKey: .fileName)
        category = try container.decodeIfPresent(MediaCategory.self, forKey: .category) ?? .uncategorized
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
    }
}

/// NEU (Bibliothek-Feature): Die komplette Bibliothek – app-weit, KEIN
/// Kunden-Datum, daher komplett unabhängig von `Client`/`ProjectManager`
/// verwaltet (siehe MediaLibraryManager/MediaLibraryStore). Enthält alle
/// drei Bibliothek-Tabs in einem Wert-Typ, damit `MediaLibraryStore` ihn
/// als Ganzes byte-vergleichen und debounced persistieren kann – exakt
/// dasselbe Diff-Muster wie `ProjectDatabaseStore` bei den einzelnen
/// Kunden-Dateien.
struct MediaLibrary: Codable, Equatable {
    var musicFiles: [SoundFile] = []
    var soundEffectFiles: [SoundFile] = []
    var mediaAssets: [MediaFile] = []

    init(
        musicFiles: [SoundFile] = [],
        soundEffectFiles: [SoundFile] = [],
        mediaAssets: [MediaFile] = []
    ) {
        self.musicFiles = musicFiles
        self.soundEffectFiles = soundEffectFiles
        self.mediaAssets = mediaAssets
    }

    // BUGFIX-VORSORGE (gleiches Muster wie Project.init(from:) /
    // Pinboard.init(from:)): `= []`-Defaults bei nicht-optionalen
    // Properties werden von der synthetisierten `Decodable`-Konformität
    // ignoriert. Fehlt z.B. `mediaAssets`, weil eine ältere Version dieses
    // Features (nur Musik/Soundeffekte, noch kein Medien-Tab) die Datei
    // geschrieben hat, würde `decode(from:)` sonst komplett scheitern und
    // die GESAMTE Bibliothek (inkl. Musik/Soundeffekte) beim Laden
    // verloren gehen. Manueller `init(from:)` mit
    // `decodeIfPresent(...) ?? []` für alle drei Arrays macht jedes
    // einzeln optional nachrüstbar.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        musicFiles = try container.decodeIfPresent([SoundFile].self, forKey: .musicFiles) ?? []
        soundEffectFiles = try container.decodeIfPresent([SoundFile].self, forKey: .soundEffectFiles) ?? []
        mediaAssets = try container.decodeIfPresent([MediaFile].self, forKey: .mediaAssets) ?? []
    }
}

extension MediaLibrary {
    /// Kleine Komfort-Hilfe: liefert die passende Sammlung für eine
    /// gegebene Kategorie, ohne dass Aufrufer (z.B. SoundLibraryView)
    /// jedes Mal selbst zwischen `musicFiles`/`soundEffectFiles`
    /// unterscheiden müssen.
    func soundFiles(for category: SoundFileCategory) -> [SoundFile] {
        switch category {
        case .music: return musicFiles
        case .soundEffect: return soundEffectFiles
        }
    }
}
