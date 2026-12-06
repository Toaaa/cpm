import SwiftUI

/// Sheet zum Bearbeiten von `MediaFile`s.
///
/// GEÄNDERT (Medien-Überarbeitung, 2026-10-02): Aus dem „Metadaten"-Blatt ist
/// ein Blatt mit genau ZWEI Angaben geworden – Titel und Kategorie.
///
/// ⚠️ WARUM DIE AUDIO-FELDER HIER RAUS SIND: Genre, Stimmung, Tonart und BPM
/// standen bisher nur deshalb im Medien-Editor, damit er genauso aussieht wie
/// der für Musik/Soundeffekte. In diesem Tab liegen aber Videos, Bilder und
/// Grafik – ein Greenscreen-Clip hat kein Genre und keinen BPM-Wert, und eine
/// Maske mit vier Feldern, die man nie ausfüllt, ist keine neutrale
/// Einheitlichkeit, sondern eine Frage, die man jedes Mal beantwortet, ohne
/// eine Antwort zu haben. Was ein Medium wirklich einordnet, ist sein Fach
/// (siehe `MediaCategory`) – und das wählt man entweder hier oder zieht die
/// Datei direkt auf die Fächer-Leiste.
///
/// GEÄNDERT (Mehrfachauswahl, 2026-09-30): Bearbeitet EINE oder MEHRERE
/// Dateien nach dem Gemischt-Prinzip: Gleiche Werte stehen im Feld,
/// unterschiedliche bleiben offen mit Hinweis, und geschrieben wird nur, was
/// angefasst wurde.
struct MediaFileMetadataEditorView: View {
    @Environment(MediaLibraryManager.self) private var libraryManager
    @Environment(\.dismiss) private var dismiss

    let files: [MediaFile]

    @State private var title: String
    /// Das gewählte Fach. `nil` heißt „(noch) gemischt": Bei mehreren Dateien
    /// mit unterschiedlichen Fächern ist keines hervorgehoben, und erst ein
    /// Klick auf eines setzt alle auf denselben Wert.
    ///
    /// ⚠️ Deshalb NICHT `MediaCategory = .uncategorized` als Startwert: Damit
    /// wäre „unverändert gelassen" nicht von „ausdrücklich ohne Kategorie" zu
    /// unterscheiden – und ein Speichern würde gemischte Fächer platt machen.
    @State private var category: MediaCategory?

    /// NEU (Gemischt-Prinzip): gemischte Felder (Hinweis) und angefasste
    /// Felder (nur die werden geschrieben).
    @State private var mixedFields: Set<String>
    @State private var touchedFields: Set<String> = []

    /// Der gemeinsame Wert einer Feldgruppe – oder `nil`, wenn gemischt.
    private static func commonValue<T: Equatable>(_ values: [T]) -> T? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// Unterscheiden sich die Einträge in diesem Feld?
    private static func containsDifference<T: Equatable>(_ values: [T]) -> Bool {
        guard let first = values.first else { return false }
        return values.contains { $0 != first }
    }

    /// Bearbeitet genau eine Datei (Aufruf aus `MediaFileTileView`).
    init(file: MediaFile) {
        self.init(files: [file])
    }

    init(files: [MediaFile]) {
        self.files = files

        let titles = files.map(\.title)
        let categories = files.map(\.category)

        _title = State(initialValue: Self.commonValue(titles) ?? "")
        _category = State(initialValue: Self.commonValue(categories))

        var mixed = Set<String>()
        if Self.containsDifference(titles) { mixed.insert("title") }
        if Self.containsDifference(categories) { mixed.insert("category") }
        _mixedFields = State(initialValue: mixed)
    }

    /// Ist dieses Feld noch gemischt (nicht vom Nutzer vereinheitlicht)?
    private func isMixed(_ field: String) -> Bool { mixedFields.contains(field) }

    /// Merkt sich, dass der Nutzer dieses Feld angefasst hat.
    private func markTouched(_ field: String) {
        touchedFields.insert(field)
        mixedFields.remove(field)
    }

    /// Platzhalter eines Feldes – bei gemischten Werten sagt er, was Tippen
    /// hier bewirkt.
    private func placeholder(_ fallback: String, field: String) -> String {
        isMixed(field) ? "Gemischt – hier tippen setzt alle" : fallback
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(files.count > 1 ? "\(files.count) Dateien bearbeiten" : "Datei bearbeiten")
                .font(.appFont(size: 15))
                .padding(.top, 16)
                .padding(.bottom, 14)

            VStack(alignment: .leading, spacing: 16) {
                titleSection
                categorySection
            }
            .padding(.horizontal, 16)

            Divider()
                .padding(.top, 12)

            HStack {
                Button("Abbrechen", role: .cancel) { dismiss() }
                Spacer()
                Button("Speichern") { save() }
                    .keyboardShortcut(.defaultAction)
                    // Bei mehreren Dateien darf der Titel gemischt (also leer)
                    // bleiben. Nur die Einzelbearbeitung braucht zwingend einen.
                    .disabled(files.count == 1 && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 420)
    }

    // MARK: - Titel

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Titel")
                .font(.appFont(size: 11))
                .foregroundStyle(.secondary)

            TextField(placeholder("Titel", field: "title"), text: $title)
                .textFieldStyle(.roundedBorder)
                .onChange(of: title) { _, _ in markTouched("title") }

            // Was das Umbenennen hier bewirkt, ist bei einer und bei mehreren
            // Dateien NICHT dasselbe – das gehört dazugeschrieben, sonst
            // erwartet man beim Stapel vergeblich neue Dateinamen.
            Text(files.count == 1
                 ? "Benennt auch die Datei um (die Endung bleibt)."
                 : "Ändert nur den angezeigten Titel. Für echte neue Dateinamen gibt es „\(files.count) Dateien umbenennen …“.")
                .font(.appFont(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Kategorie

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Kategorie")
                .font(.appFont(size: 11))
                .foregroundStyle(.secondary)

            // Als Kacheln statt als Aufklappmenü: Alle Fächer mit ihrem Symbol
            // auf einen Blick – dieselbe Sprache wie die Leiste im
            // Medien-Tab, damit man beides zusammenbringt.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], spacing: 6) {
                ForEach(MediaCategory.allCases) { option in
                    categoryButton(option)
                }
            }

            Text(hintText)
                .font(.appFont(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hintText: String {
        if isMixed("category") {
            return "Gemischt – die markierten Dateien liegen in verschiedenen Fächern. Ein Klick auf ein Fach legt alle hinein."
        }
        return category?.hint ?? "Ein Fach hilft beim Wiederfinden: In der Leiste des Medien-Tabs lässt sich danach filtern."
    }

    private func categoryButton(_ option: MediaCategory) -> some View {
        let isSelected = category == option
        let tint = LibraryBadgeStyling.categoryColor(option)

        return Button {
            category = option
            markTouched("category")
        } label: {
            HStack(spacing: 6) {
                Image(systemName: option.symbolName)
                    .font(.system(size: 11))
                    .frame(width: 14)
                Text(option.title)
                    .font(.appFont(size: 11.5))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            // Volle Breite der Rasterspalte, damit alle Kacheln gleich groß
            // sind – ein Knopf mit `Spacer` würde sonst je nach Textlänge
            // unterschiedlich breit.
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? tint.opacity(0.9) : Color.secondary.opacity(0.1))
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Speichern

    private func save() {
        // GEÄNDERT (Gemischt-Prinzip): nur anfassen, was der Nutzer angefasst
        // hat – sonst würden gemischte Werte stillschweigend platt gemacht.
        var change = MediaFileChange()
        if touchedFields.contains("title") {
            change.title = .set(title.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // ⚠️ Nur ein ECHTES Fach wird geschrieben. `category == nil` heißt
        // „unverändert gelassen" (gemischt).
        if touchedFields.contains("category"), let category {
            change.category = .set(category)
        }

        // ⚠️ TITEL BEI EINER DATEI: Über `renameMediaFile`, weil das – wie das
        // Umbenennen im Kontextmenü – auch die DATEI umbenennt. Bei mehreren
        // Dateien geht das nicht (zwei Dateien können nicht gleich heißen):
        // Dort setzt `updateMediaFiles` nur den angezeigten Titel, die
        // Dateinamen bleiben – für echte neue Dateinamen gibt es den
        // Menüeintrag „N Dateien umbenennen …“ mit der Nummerierung.
        //
        // NEU (⌘Z, 2026-10-02): Für den Nutzer ist das EIN Vorgang („OK" im
        // Editor). Der Titel wird gesetzt, zusammengefasst wird automatisch –
        // beide Aufrufe fallen in dieselbe Runloop-Runde.
        UndoService.shared.describe(files.count == 1 ? "Bearbeiten" : "Bearbeiten (\(files.count) Dateien)")
        if files.count == 1, let only = files.first, touchedFields.contains("title") {
            libraryManager.renameMediaFile(id: only.id, newTitle: title)
            change.title = .unchanged
        }

        libraryManager.updateMediaFiles(ids: files.map(\.id), change: change)
        dismiss()
    }
}
