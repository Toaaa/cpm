import SwiftUI

/// NEU (Bibliothek-Feature, Phase 12): Sheet zum Bearbeiten von Titel,
/// Genre, Stimmung, Tonart und BPM eines `SoundFile`s. Wird aus dem
/// Kontextmenü einer `SoundFileRowView` geöffnet (siehe dort,
/// "Bearbeiten..."). Bewusst mit eigenem, lokalem `@State` statt direkt an
/// `libraryManager.library...` zu binden – die Felder werden erst beim
/// Tippen auf "Speichern" tatsächlich übernommen, ein Abbrechen darf keine
/// Zwischenstände hinterlassen.
///
/// GEÄNDERT (Mehrfachauswahl, 2026-09-30): Bearbeitet EINE oder MEHRERE
/// Dateien. Bei mehreren gilt das Gemischt-Prinzip (siehe die Erklärung an
/// `files`).
///
/// BPM wird als reiner Text erfasst statt über ein `Stepper`/eine
/// `NumberFormatter`-Bindung (Phase 12b) – einfacher umzusetzen, und
/// Nutzer tippen BPM-Werte ohnehin meist direkt ein (z.B. aus einer DAW
/// abgelesen).
struct SoundFileMetadataEditorView: View {
    @Environment(MediaLibraryManager.self) private var libraryManager
    @Environment(\.dismiss) private var dismiss

    /// GEÄNDERT (Mehrfachauswahl, 2026-09-30): Der Editor bearbeitet jetzt
    /// EINE oder MEHRERE Dateien.
    ///
    /// Bei mehreren gilt das GEMISCHT-PRINZIP:
    /// - Gleiche Werte stehen im Feld, unterschiedliche bleiben LEER mit dem
    ///   Hinweis „Gemischt" (siehe `mixedFields`).
    /// - Geschrieben wird ein Feld NUR, wenn es angefasst wurde
    ///   (`touchedFields`). Dadurch bleibt bei jedem einzelnen Eintrag stehen,
    ///   was er vorher hatte – das Umschalten des Copyrights (der häufigste
    ///   Fall) lässt Titel, Artist, Genre … also unangetastet.
    let files: [SoundFile]
    let category: SoundFileCategory

    @State private var title: String
    // NEU (Titel/Artist-Trennung): eigenes, vom Titel komplett getrenntes
    // Feld – siehe `SoundFile.artist`. Leer ist der Normalfall (frisch
    // importierte Tracks haben standardmäßig keinen Artist).
    @State private var artist: String
    // GEÄNDERT (Mehrfach-Genres/-Stimmungen): war vorher je ein einzelner
    // `String`, jetzt `[String]` – editiert über `TagListEditorView`.
    @State private var genres: [String]
    @State private var moods: [String]
    @State private var key: String
    @State private var bpmText: String
    // NEU (YouTube-Copyright-Badge): siehe Toggle unten. Lokaler State
    // nach demselben Prinzip wie alle anderen Felder dieser View – erst
    // beim Tippen auf "Speichern" wird der Wert tatsächlich übernommen.
    @State private var isCopyrighted: Bool

    /// NEU (Gemischt-Prinzip): Welche Felder sind gemischt? Der Hinweis
    /// verschwindet, sobald das Feld angefasst wurde – dann bestimmt der
    /// eingetippte Wert alle markierten Einträge.
    @State private var mixedFields: Set<String>
    /// NEU (Gemischt-Prinzip): Welche Felder der Nutzer angefasst hat. NUR
    /// diese werden gespeichert (siehe `save()`).
    @State private var touchedFields: Set<String> = []

    // NEU (Epidemic-Sound-Integration): Treffer der Titel-Suche über
    // EpidemicSoundMetadataService – der Nutzer wählt aus der
    // (unscharfen) Trefferliste manuell den passenden Track aus, siehe
    // `applyEpidemicResult(_:)`. Bei mehreren markierten Dateien entfällt
    // die Suche: Es gibt keinen einzelnen Titel, nach dem man suchen könnte.
    @State private var epidemicResults: [EpidemicTrackResult] = []
    @State private var isSearchingEpidemic = false
    @State private var epidemicSearchError: String?

    /// Der gemeinsame Wert einer Feldgruppe – oder `nil`, wenn er gemischt ist.
    private static func commonValue<T: Equatable>(_ values: [T]) -> T? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// Unterscheiden sich die Einträge in diesem Feld?
    private static func containsDifference<T: Equatable>(_ values: [T]) -> Bool {
        guard let first = values.first else { return false }
        return values.contains { $0 != first }
    }

    /// Bearbeitet genau eine Datei (Aufruf aus `SoundFileRowView`).
    init(file: SoundFile, category: SoundFileCategory) {
        self.init(files: [file], category: category)
    }

    init(files: [SoundFile], category: SoundFileCategory) {
        self.files = files
        self.category = category

        // Die Werte je Feld EINMAL ausrechnen: „gemeinsam vorhanden" für das
        // Feld selbst, „unterschiedlich" für den Hinweis.
        let titles = files.map(\.title)
        let artists = files.map { $0.artist ?? "" }
        let genreLists = files.map(\.genres)
        let moodLists = files.map(\.moods)
        let keys = files.map { $0.key ?? "" }
        let bpms = files.map { $0.bpm.map(String.init) ?? "" }
        let copyrights = files.map(\.isCopyrighted)

        _title = State(initialValue: Self.commonValue(titles) ?? "")
        _artist = State(initialValue: Self.commonValue(artists) ?? "")
        _genres = State(initialValue: Self.commonValue(genreLists) ?? [])
        _moods = State(initialValue: Self.commonValue(moodLists) ?? [])
        _key = State(initialValue: Self.commonValue(keys) ?? "")
        _bpmText = State(initialValue: Self.commonValue(bpms) ?? "")
        _isCopyrighted = State(initialValue: Self.commonValue(copyrights) ?? false)

        var mixed = Set<String>()
        if Self.containsDifference(titles) { mixed.insert("title") }
        if Self.containsDifference(artists) { mixed.insert("artist") }
        if Self.containsDifference(genreLists) { mixed.insert("genres") }
        if Self.containsDifference(moodLists) { mixed.insert("moods") }
        if Self.containsDifference(keys) { mixed.insert("key") }
        if Self.containsDifference(bpms) { mixed.insert("bpm") }
        if Self.containsDifference(copyrights) { mixed.insert("copyright") }
        _mixedFields = State(initialValue: mixed)
    }

    /// Ist dieses Feld noch gemischt (also nicht vom Nutzer vereinheitlicht)?
    private func isMixed(_ field: String) -> Bool { mixedFields.contains(field) }

    /// Merkt sich, dass der Nutzer dieses Feld angefasst hat – und blendet den
    /// Gemischt-Hinweis aus, weil jetzt ein Wert für alle gilt.
    private func markTouched(_ field: String) {
        touchedFields.insert(field)
        mixedFields.remove(field)
    }

    /// Platzhalter eines Feldes: Bei gemischten Werten sagt er, was ein
    /// Eintrag hier bewirkt.
    private func placeholder(_ fallback: String, field: String) -> String {
        isMixed(field) ? "Gemischt – hier tippen setzt alle" : fallback
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(files.count > 1 ? "\(files.count) Dateien bearbeiten" : "Track bearbeiten")
                .font(.appFont(size: 15))
                .padding(.top, 16)
                .padding(.bottom, 12)

            Form {
                TextField(placeholder("Titel", field: "title"), text: $title)
                    .onChange(of: title) { _, _ in markTouched("title") }
                // NEU (Titel/Artist-Trennung): direkt unter dem Titel, da
                // beide Felder inhaltlich zusammengehören (siehe auch die
                // neue, zweizeilige Darstellung in `SoundFileRowView`).
                TextField(placeholder("Artist", field: "artist"), text: $artist)
                    .onChange(of: artist) { _, _ in markTouched("artist") }
                // NEU (YouTube-Copyright-Badge): Steuert, ob in
                // `SoundFileRowView` das Copyright-Icon neben dem Titel
                // erscheint. Direkt unter Titel/Artist platziert, da es
                // inhaltlich noch zur "Stammdaten"-Zeile gehört, bevor die
                // freitextigen Genre/Stimmung-Listen kommen.
                Toggle(
                    isMixed("copyright")
                        ? "Urheberrechtlich geschützt (gemischt)"
                        : "Urheberrechtlich geschützt",
                    isOn: $isCopyrighted
                )
                .onChange(of: isCopyrighted) { _, _ in markTouched("copyright") }
                TagListEditorView(label: "Genre", values: $genres)
                    .onChange(of: genres) { _, _ in markTouched("genres") }
                TagListEditorView(label: "Stimmung", values: $moods)
                    .onChange(of: moods) { _, _ in markTouched("moods") }
                TextField(placeholder("Tonart", field: "key"), text: $key)
                    .onChange(of: key) { _, _ in markTouched("key") }
                TextField(placeholder("BPM", field: "bpm"), text: $bpmText)
                    // NEU (Phase 12b): Verhindert, dass nicht-numerische
                    // Zeichen überhaupt erst im Feld landen, statt erst
                    // beim Speichern zu validieren.
                    .onChange(of: bpmText) { _, newValue in
                        let filtered = newValue.filter(\.isNumber)
                        if filtered != newValue { bpmText = filtered }
                        markTouched("bpm")
                    }

                if !mixedFields.isEmpty {
                    Section {
                        Text("Gemischt: Felder mit diesem Hinweis sind bei den markierten Dateien unterschiedlich belegt. Leer lassen heißt: Die Werte bleiben verschieden – tippen heißt: Alle bekommen denselben Wert.")
                            .font(.appFont(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // NEU (Epidemic-Sound-Integration): Sucht anhand des
                // aktuellen Titels im Epidemic-Sound-Katalog und bietet
                // die Treffer zur Auswahl an – übernimmt bei Auswahl
                // Genre/Stimmung/BPM in den lokalen `@State` (siehe
                // `applyEpidemicResult(_:)`). Tonart bleibt unangetastet,
                // da die API dafür keine Daten liefert.
                //
                // Bei MEHREREN markierten Dateien entfällt die Suche: Es gibt
                // keinen einzelnen Titel, nach dem man suchen könnte.
                if files.count == 1 {
                    Section {
                    HStack {
                        Button {
                            searchEpidemic()
                        } label: {
                            if isSearchingEpidemic {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Bei Epidemic Sound suchen", systemImage: "magnifyingglass")
                            }
                        }
                        .disabled(isSearchingEpidemic || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Spacer()
                    }

                    if let epidemicSearchError {
                        Text(epidemicSearchError)
                            .foregroundStyle(.red)
                            .font(.appFont(size: 11))
                    }

                    ForEach(epidemicResults) { result in
                        Button {
                            applyEpidemicResult(result)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.title)
                                    .font(.appFont(size: 13))
                                Text(result.displaySubtitle)
                                    .font(.appFont(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                } // schließt `if files.count == 1` (Epidemic-Suche)
            }
            .padding(.horizontal, 16)

            Divider()
                .padding(.top, 8)

            HStack {
                Button("Abbrechen", role: .cancel) { dismiss() }
                Spacer()
                Button("Speichern") { save() }
                    .keyboardShortcut(.defaultAction)
                    // Bei mehreren Dateien darf der Titel gemischt (also leer)
                    // bleiben – dann wird er eben nicht angefasst. Nur die
                    // Einzelbearbeitung braucht zwingend einen Titel.
                    .disabled(files.count == 1 && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 360)
    }

    private func save() {
        // Leere Zeilen (z.B. eine per "+" hinzugefügte, aber nie
        // befüllte) werden hier stillschweigend entfernt statt das
        // Speichern zu blockieren. Keine Dedupe-Logik – doppelte
        // Genres/Stimmungen sind erlaubt.
        let trimmedGenres = genres.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let trimmedMoods = moods.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // NEU (Titel/Artist-Trennung): leerer Artist wird als `nil`
        // gespeichert statt als leerer String – konsistent zu `key` oben
        // und Grundlage dafür, dass `SoundFileRowView` die Artist-Zeile
        // beim Fehlen komplett ausblendet, statt eine leere Zeile zu
        // reservieren.
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)

        // GEÄNDERT (Gemischt-Prinzip): Es werden NUR die Felder geschrieben,
        // die der Nutzer angefasst hat. Alles andere bleibt bei jedem
        // markierten Eintrag so, wie es war – sonst würde ein gemeinsames
        // Bearbeiten gemischte Werte stillschweigend platt machen.
        var change = SoundFileChange()
        if touchedFields.contains("title") {
            change.title = .set(title.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if touchedFields.contains("artist") {
            change.artist = .set(trimmedArtist.isEmpty ? nil : trimmedArtist)
        }
        if touchedFields.contains("genres") {
            change.genres = .set(trimmedGenres)
        }
        if touchedFields.contains("moods") {
            change.moods = .set(trimmedMoods)
        }
        if touchedFields.contains("key") {
            change.key = .set(trimmedKey.isEmpty ? nil : trimmedKey)
        }
        if touchedFields.contains("bpm") {
            change.bpm = .set(Int(bpmText))
        }
        if touchedFields.contains("copyright") {
            change.isCopyrighted = .set(isCopyrighted)
        }

        libraryManager.updateSoundFiles(ids: files.map(\.id), category: category, change: change)
        dismiss()
    }

    // NEU (Epidemic-Sound-Integration): Stößt die Titel-Suche über
    // `EpidemicSoundMetadataService` an. Läuft in einem eigenen Task,
    // damit die Sheet-UI währenddessen nicht blockiert.
    private func searchEpidemic() {
        isSearchingEpidemic = true
        epidemicSearchError = nil
        Task {
            do {
                let results = try await EpidemicSoundMetadataService.shared.searchTracks(term: title)
                await MainActor.run {
                    epidemicResults = results
                    isSearchingEpidemic = false
                }
            } catch {
                await MainActor.run {
                    epidemicSearchError = error.localizedDescription
                    isSearchingEpidemic = false
                }
            }
        }
    }

    // NEU (Epidemic-Sound-Integration): Übernimmt Genre/Stimmung/BPM eines
    // ausgewählten Suchtreffers in den lokalen `@State` – wie beim Rest
    // dieser View wird dadurch NICHTS direkt im `libraryManager`
    // geändert, sondern erst beim anschließenden Tippen auf "Speichern"
    // (siehe `save()`). `key` bleibt unangetastet, die Epidemic-Sound-API
    // liefert dafür keine Daten (siehe
    // `EpidemicSoundMetadataService`-Kommentar).
    //
    // GEÄNDERT (Titel/Artist-Trennung): `mainArtists` lieferte die API
    // schon immer (Grundlage für `EpidemicTrackResult.displaySubtitle` in
    // der Trefferliste), wurde bisher aber nirgends übernommen, weil es
    // noch kein eigenes `artist`-Feld gab. Mehrere Artists werden dabei zu
    // einem einzigen, kommagetrennten String zusammengefasst (z.B.
    // "Artist One, Artist Two") – ein eigenes `[String]`-Array wie bei
    // Genre/Stimmung wäre hier Overkill, ein Track hat i.d.R. nur eine
    // Handvoll Interpreten, die als EIN Feld unter dem Titel angezeigt
    // werden (siehe `SoundFileRowView`).
    private func applyEpidemicResult(_ result: EpidemicTrackResult) {
        // NEU: Titel wird jetzt ebenfalls vom ausgewählten Epidemic-Sound-
        // Treffer übernommen, analog zu Artist/Genre/Stimmung/BPM – der
        // Nutzer sucht ja gezielt nach einem Track und möchte i.d.R. dessen
        // "echten" Titel übernehmen statt ihn manuell abzutippen.
        title = result.title
        if !result.mainArtists.isEmpty {
            artist = result.mainArtists.joined(separator: ", ")
        }
        genres = result.genres.map(\.name)
        moods = result.moods.map(\.name)
        if let bpm = result.bpm {
            bpmText = String(bpm)
        }
        epidemicResults = []
    }
}
