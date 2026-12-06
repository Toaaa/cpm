import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// NEU (Medien-Überarbeitung): Sortierung der Medien-Dateien.
///
/// Bewusst OHNE "Dauer" und "Größe": Beide Werte werden erst asynchron
/// ermittelt (siehe `MediaFileInfoProvider`) – eine Sortierung danach
/// würde ein vollständiges Vorablesen aller Dateien erzwingen und den Tab
/// beim Öffnen spürbar bremsen. Die fünf verbleibenden Ordnungen stehen
/// sofort zur Verfügung, weil sie im Modell selbst liegen.
enum MediaSortOrder: String, CaseIterable, Identifiable {
    case newest
    case oldest
    case name
    case kind
    /// NEU (Medien-Überarbeitung, 2026-10-02): Die Fächer in der Reihenfolge
    /// der Leiste, innerhalb eines Fachs die neuesten zuerst. Seit es die
    /// Fächer gibt, ist das die naheliegendste Ordnung überhaupt – man will
    /// wissen, was zu einem Fach gehört.
    case category

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest: return "Neueste zuerst"
        case .oldest: return "Älteste zuerst"
        case .name: return "Name (A–Z)"
        case .kind: return "Nach Art"
        case .category: return "Nach Kategorie"
        }
    }

    var symbolName: String {
        switch self {
        case .newest: return "arrow.down"
        case .oldest: return "arrow.up"
        case .name: return "textformat.abc"
        case .kind: return "square.grid.2x2"
        case .category: return "tray.full"
        }
    }
}

/// GEÄNDERT (Medien-Überarbeitung): Der "Medien"-Tab zeigt die Dateien
/// jetzt als RASTER mit großen Standbildern statt als Namensliste.
///
/// GRUND: In diesem Bereich liegt überwiegend Videomaterial (Overlays,
/// Greenscreens, Memes) – gesucht wird nach dem BILD, nicht nach dem
/// Dateinamen. Eine Textzeile mit einem kleinen Typ-Symbol war dafür die
/// falsche Darstellung.
///
/// Neu gegenüber der Liste:
///  * Kacheln mit Standbild, Dauer, Auflösung und Dateigröße
///    (siehe `MediaFileTileView`).
///  * **Scrubben durch Videos per Mausbewegung**, ohne Ton.
///  * NEU (2026-10-02): eine **Fächer-Leiste** (Memes, Overlays, Logos, …)
///    über dem Raster. Jede Datei liegt in genau einem Fach, und eine Datei
///    wird per **Drag & Drop direkt auf ein Fach** gelegt (siehe
///    `handleCategoryDrop`) – der schnellste Weg, Material einzusortieren,
///    den es gibt.
///  * Art-Filter mit Anzahl (Videos / Bilder / Audio / Sonstiges).
///  * Sortierung (neueste, älteste, Name, Art, Kategorie).
///
/// GEÄNDERT (2026-10-02): Die Metadaten-Filter (Genre/Stimmung/Tonart/BPM)
/// sind ENTFALLEN, und mit ihnen die Felder im Modell. Sie waren nur da,
/// damit dieser Tab genauso aussieht wie der für Musik – zu suchen gibt es
/// in einem Ordner voller Videos, Bilder und Grafik aber nichts darin
/// (siehe `MediaCategory`). Die Suche durchsucht jetzt Titel, Dateiname und
/// Fach.
struct MediaAssetsView: View {
    @Environment(MediaLibraryManager.self) private var libraryManager

    /// Der Suchtext. Kam vorher aus `LibraryMetadataFilter` – der war auf die
    /// Audio-Felder zugeschnitten und ist mit ihnen entfallen.
    @State private var searchText = ""
    /// Das gewählte Fach. `nil` = „Alle".
    ///
    /// ⚠️ GEÄNDERT (Wunsch 2026-10-04): Liegt nicht mehr hier als `@State`,
    /// sondern als Bindung bei `ContentView`. Grund: Die Fächer lassen sich
    /// jetzt auch von AUSSEN wählen – über die globale Suche (⌘F, z. B. „gre"
    /// → Greenscreen, siehe `GlobalSearchResult.mediaCategory`). Zwei Orte
    /// (Suche und Fächer-Leiste) brauchen EINE Quelle der Wahrheit. Nebeneffekt:
    /// Der Filter überlebt jetzt einen Wechsel in einen anderen Bibliothek-
    /// Bereich und zurück.
    @Binding var categoryFilter: MediaCategory?
    /// Das Fach, über dem gerade eine Datei schwebt – nur für die
    /// Hervorhebung beim Ziehen (siehe `categoryChip`).
    @State private var dropTargetCategory: MediaCategory?
    @State private var isDropTargeted = false
    /// Wann zuletzt ein Drop auf einem FACHE verarbeitet wurde.
    ///
    /// ⚠️ SCHUTZ GEGEN DOPPELTEN DROP (2026-10-02): Die Fächer liegen INNERHALB
    /// der Fläche, die den Import des ganzen Tabs annimmt. Nach der
    /// Drag-&-Drop-Regel gewinnt das innerste Ziel – aber wenn das aus
    /// irgendeinem Grund doch nicht gilt (oder ein System das Ereignis an
    /// beide meldet), läge die Datei zweimal im Media-Ordner: einmal richtig
    /// im Fach, einmal als Kopie mit UUID-Präfix (siehe
    /// `FileSystemService.copyFile`). Deshalb merkt sich der Tab-Import, dass
    /// gerade eben schon ein Fach zuständig war.
    @State private var lastCategoryDropAt = Date.distantPast
    /// NEU: Art-Filter. `nil` = "Alle".
    @State private var kindFilter: MediaFileKind?
    @State private var sortOrder: MediaSortOrder = .newest
    /// NEU: Der gemeinsame Videoplayer fürs Scrubben (siehe
    /// `VideoScrubController`) – lebt hier, damit ALLE Kacheln denselben
    /// benutzen, und wird per `.environment(...)` an sie weitergereicht.
    @State private var scrubController = VideoScrubController()

    /// GEÄNDERT (Bugfix, Type-to-Search im Bibliothek-Modus): siehe
    /// Kommentar in `SoundLibraryView` – gleiches Prinzip, hier für den
    /// "Medien"-Tab.
    var isSearchFieldFocused: FocusState<Bool>.Binding
    @State private var isEditorSheetPresented = false
    /// GEÄNDERT (Mehrfachauswahl, 2026-09-30): Die per Klick markierten
    /// Dateien – in MARKIERUNGSREIHENFOLGE, weil das gemeinsame Umbenennen
    /// die Nummern danach vergibt (`Name [1]`, `Name [2]` …).
    ///
    /// Vorher war das genau EIN Element (`selectedFileID`). Die
    /// Einzelauswahl bleibt der Normalfall: ⌘ schaltet eine Datei hinzu oder
    /// weg, ⇧ wählt einen Bereich, ohne Modifizierer wird nur die geklickte
    /// Datei markiert (siehe `selectFile`).
    @State private var selectedFileIDs = OrderedSelection<UUID>()
    /// NEU (Wunsch 2026-10-02): Welche Kachel gerade umbenannt wird.
    ///
    /// ⚠️ WARUM NICHT MEHR IN DER KACHEL: Der Umbenennen-Modus muss von außen
    /// startbar sein – die Eingabetaste kennt nur die Auswahl, nicht die
    /// einzelne Kachel (siehe `KeyboardActionController`).
    @State private var renamingFileID: UUID?
    /// Der Anker für die ⇧-Bereichsauswahl (siehe `selectFile`).
    @State private var lastClickedFileID: UUID?
    /// NEU (Mehrfach-Umbenennen): die markierten Dateien, solange das Blatt
    /// offen ist.
    @State private var filesPendingMultiRename: [MediaFile] = []
    @State private var isMultiRenameSheetPresented = false
    /// NEU (Gemischt-Prinzip): die markierten Dateien für das gemeinsame
    /// Bearbeiten, solange das Blatt offen ist.
    @State private var filesPendingMultiEdit: [MediaFile] = []
    @State private var isMultiEditSheetPresented = false

    /// Die Rechtecke der Kacheln (siehe `handleSpaceKey`). Sie werden von den
    /// Kacheln selbst gemeldet, weil nur eine Kachel weiß, wo sie liegt.
    ///
    /// ⚠️ Warum nicht das Rechteck der Auswahl aus der Liste rechnen: Die
    /// Kachelbreite ist `adaptive` (die Spaltenzahl folgt der Fensterbreite),
    /// und die Liste scrollt – eine Rechnung aus Zeile/Spalte wäre falsch,
    /// sobald sich eines von beidem ändert.
    @State private var tileFrames = TileFrameStore()
    /// NEU (Bugfix „Drag erzeugt Kopien"): Rückmeldung, wenn beim Import
    /// Dateien übersprungen wurden – gleiches Muster und gleicher Text wie
    /// in `SoundLibraryView`.
    @State private var showingDuplicateAlert = false
    @State private var duplicateAlertMessage = ""
    /// NEU (Feature „Überall mit ⌘⌫ löschen"): Rückfrage, bevor die
    /// ausgewählte Datei von der Festplatte verschwindet.
    @State private var showingDeleteMediaConfirm = false
    @State private var mediaFileToDelete: MediaFile?

    // NEU (Feature „Überall mit ⌘⌫ löschen"): Der Verteiler für die beiden
    // Lösch-Tastenkürzel – siehe `KeyboardActionController`.
    @Environment(KeyboardActionController.self) private var deleteController

    /// Alle Medien-Dateien, UNGEFILTERT – Basis sowohl für das Raster als
    /// auch für die Filter-Zahlen und die verfügbaren Filter-Werte, damit
    /// die Filter beim aktiven Filtern nicht ihre eigenen Optionen
    /// "wegfiltern" (gleiches Prinzip wie `SoundLibraryView.files`).
    private var files: [MediaFile] {
        libraryManager.library.mediaAssets
    }

    var body: some View {
        // Alle abgeleiteten Werte EINMAL pro Render berechnen: `files`
        // würde sonst mehrfach komplett durchlaufen (einmal für die Liste,
        // je einmal für die verfügbaren Werte und die Art-Zahlen).
        let allFiles = files
        let snapshot = libraryManager.mediaAssetList.snapshot(files: allFiles,
            revision: libraryManager.libraryRevision, search: searchText,
            kind: kindFilter, category: categoryFilter, sort: sortOrder)
        let visible = snapshot.files

        VStack(spacing: 0) {
            header(
                total: allFiles.count,
                shown: visible.count,
                kindCounts: snapshot.kindCounts,
                categoryCounts: snapshot.categoryCounts
            )
            Divider()

            // GEÄNDERT (YouTube-Suche, 2026-10-02): Bei aktiver Suche bleibt
            // das Raster stehen (es ist dann eben leer) und darunter steht der
            // YouTube-Eintrag – so wie bei den anderen Tabs. Ohne Suchbegriff
            // bleibt der gewohnte leere Zustand.
            if visible.isEmpty && !hasActiveSearch {
                emptyState(hasFiles: !allFiles.isEmpty)
            } else {
                VStack(spacing: 0) {
                    grid(visible)

                    if hasActiveSearch {
                        ExternalSearchRowView(query: searchText) {
                            openExternalSearch()
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                    }
                }
            }
        }
        .environment(scrubController)
        // Finder-Drops beliebiger Dateitypen, analog zu `SoundLibraryView`
        // (nur ohne die dortige Beschränkung auf Audiodateien).
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .alert("Import", isPresented: $showingDuplicateAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(duplicateAlertMessage)
        }
        // NEU (Feature „Überall mit ⌘⌫ löschen"): Rückfrage für ⌘⌫ –
        // ⇧⌘⌫ löscht dagegen sofort.
        .alert("Datei wirklich löschen?", isPresented: $showingDeleteMediaConfirm) {
            Button("Abbrechen", role: .cancel) { mediaFileToDelete = nil }
            Button("Löschen", role: .destructive) {
                deleteSelectedMediaFile()
                mediaFileToDelete = nil
            }
        } message: {
            Text(deleteConfirmationMessage)
        }
        // NEU (Mehrfach-Umbenennen): dasselbe Blatt wie im Projektbereich –
        // eine Regel für die Nummerierung an einer Stelle
        // (`MultiRenamePlanner`).
        .sheet(isPresented: $isMultiRenameSheetPresented) {
            MultiRenameSheet(
                existing: filesPendingMultiRename.map(\.fileName),
                onCancel: {
                    filesPendingMultiRename = []
                    isMultiRenameSheetPresented = false
                },
                onConfirm: { baseName in
                    applyMultiRename(baseName: baseName)
                    isMultiRenameSheetPresented = false
                }
            )
        }
        // NEU (Gemischt-Prinzip): gemeinsames Bearbeiten mehrerer Dateien.
        .sheet(isPresented: $isMultiEditSheetPresented) {
            MediaFileMetadataEditorView(files: filesPendingMultiEdit)
        }
        // NEU: Type-to-Search – siehe TypeToFocusSearchModifier.
        .typeToFocusSearch(
            text: $searchText,
            isFocused: isSearchFieldFocused,
            isSuppressed: {
                isEditorSheetPresented
                    || isMultiRenameSheetPresented || isMultiEditSheetPresented
            }
        )
        // NEU (Leertaste-Pause): siehe ausführlicher Kommentar in
        // `SoundLibraryView` – hier für den "Medien"-Tab, relevant falls im
        // Hintergrund noch ein Track aus "Musik"/"Soundeffekte" läuft,
        // während man bereits im Medien-Tab weiterstöbert.
        // NEU (Leertaste): Im Medien-Tab öffnet die Leertaste die Vorschau
        // der ausgewählten Datei – wie im Finder. Ist nichts ausgewählt,
        // behält sie ihre bisherige Aufgabe (eine im Hintergrund laufende
        // Musik-/Soundeffekt-Wiedergabe anzuhalten).
        .background(
            Button("Vorschau") {
                handleSpaceKey()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!canUseSpaceKey)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        )
        // NEU (Mehrfachauswahl): ⌘A markiert alles, was gerade sichtbar ist –
        // ohne das ist „alle durchbenennen" bei vielen Dateien nicht
        // praktikabel. Solange das Suchfeld fokussiert ist, bleibt ⌘A
        // deaktiviert und markiert dort wie gewohnt den Text.
        .background(
            Button("Alle auswählen") {
                selectedFileIDs = OrderedSelection(visible.map(\.id))
            }
            .keyboardShortcut("a", modifiers: .command)
            .disabled(isSearchFieldFocused.wrappedValue)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        )
        // Beim Verlassen des Tabs das Scrubben beenden – sonst liefe ein
        // Video weiter, dessen Kachel gar nicht mehr sichtbar ist.
        .onDisappear {
            // GEÄNDERT: `tearDown()` statt nur `pauseScrubbing()` – es entlädt
            // das Video UND gibt den Security-Scope des Media Ordners wieder
            // frei (siehe `VideoScrubController`).
            scrubController.tearDown()
            // Ein offenes Vorschaufenster gehört ebenfalls aufgeräumt, sonst
            // bliebe es über dem nächsten Tab stehen (und der Scope offen).
            QuickLookController.shared.close()
            // NEU (Feature „Überall mit ⌘⌫ löschen"): In diesem Tab gibt es
            // nichts mehr zu löschen.
            deleteController.remove(.media)
        }
        // NEU (Feature „Überall mit ⌘⌫ löschen"): Diesen Bereich beim
        // Verteiler anmelden – siehe `syncDeleteTarget()`.
        .onAppear { syncDeleteTarget() }
        .onChange(of: selectedFileIDs) { _, _ in syncDeleteTarget() }
    }

    // MARK: - Raster

    private func grid(_ files: [MediaFile]) -> some View {
        // NEU (Einstellungen-Ausbau): Der Bereich, in dem sich die
        // Spaltenbreite einpendelt, ist einstellbar (siehe
        // `LibrarySettings.tileMinWidth`/`.tileMaxWidth`).
        //
        // Die Untergrenze wird zusätzlich hart auf 120 begrenzt: Eine
        // versehentlich auf 0 gesetzte Einstellungsdatei würde sonst in
        // eine Spaltenbreite von 0 führen, und das Raster wäre unsichtbar –
        // ein Fehler, den man kaum auf die Einstellungen zurückführt.
        let librarySettings = AppSettingsStore.shared.data.library
        let minimum = max(120, librarySettings.tileMinWidth)
        let maximum = max(minimum, librarySettings.tileMaxWidth)

        return ScrollView {
            LazyVGrid(
                // `adaptive`: Die Kachelbreite folgt der Fensterbreite –
                // bei einem breiten Fenster passen mehr Spalten
                // nebeneinander, statt dass die Kacheln immer größer werden.
                columns: [GridItem(.adaptive(minimum: minimum, maximum: maximum), spacing: 14)],
                alignment: .leading,
                spacing: 14
            ) {
                ForEach(files) { file in
                    mediaTile(file, in: files)
                }
            }
            .padding(14)
        }
    }

    /// EINE Raster-Kachel samt ihrer Modifier.
    ///
    /// ⚠️ WARUM AUSGELAGERT (2026-10-11): Der Melder des Kachel-Rechtecks
    /// (`.screenFrameProbe`) kam als weitere Modifier-Kette an einen Ausdruck,
    /// der dem Swift-Type-Checker ohnehin schon zu groß war („unable to
    /// type-check this expression in reasonable time"). Es ist außerdem GENAU
    /// das Muster, das dieselbe Datei schon kennt: Ein `let` ODER ein
    /// ausgeschriebener Closure-Body vor der großen Kachel-Initialisierung
    /// lässt die `ForEach`-Überladung mehrdeutig werden (`ForEach(_:content:)`
    /// über eine Sammlung gegen die `Binding`-Variante) – als eigene Funktion
    /// mit expliziter Signatur ist der Aufruf dagegen EIN Ausdruck.
    @ViewBuilder
    private func mediaTile(_ file: MediaFile, in files: [MediaFile]) -> some View {
        MediaFileTileView(
            file: file,
            isEditorSheetPresented: $isEditorSheetPresented,
            // NEU (Wunsch 2026-10-02): Der Umbenennen-Modus liegt jetzt hier –
            // damit kann ihn auch die Eingabetaste starten (siehe `rename:`
            // unten in `syncDeleteTarget`).
            isRenamingTitle: Binding(
                get: { renamingFileID == file.id },
                set: { newValue in renamingFileID = newValue ? file.id : nil }
            ),
            isSelected: selectedFileIDs.contains(file.id),
            onSelect: {
                selectFile(file, in: files)
                // NEU (Feature „Überall mit ⌘⌫ löschen"): Merken, dass hier
                // gearbeitet wurde – daran erkennt der Verteiler, wen das
                // Kürzel treffen soll.
                deleteController.noteInteraction(in: .media)
            },
            // NEU (Mehrfachauswahl): gemeinsames Umbenennen der markierten
            // Dateien.
            multiSelectionCount: selectedFileIDs.count,
            onMultiRename: {
                startMultiRename(clicked: file)
            },
            onMultiEdit: {
                startMultiEdit(clicked: file)
            }
        )
        // GEÄNDERT (Performance, 2026-10-11): Der Melder hängt nur noch an der
        // AUSGEWÄHLTEN Kachel – gelesen wird der Wert ausschließlich für sie
        // (siehe `QuickLookController.shared.toggle(… sourceFrameOnScreen:)`).
        // Vorher erzeugte JEDE sichtbare Kachel ein echtes AppKit-`NSView`
        // samt Scroll-Beobachtung und Koordinaten-Umrechnung pro Layout – bei
        // einem gefüllten Raster also ein paar Dutzend statt einem.
        //
        // ⚠️ `selectedFileIDs.first` und nicht `selectedFile?.id`: `selectedFile`
        // ist die erste markierte Datei (siehe dort) – die ID direkt zu
        // vergleichen ist derselbe Wert, aber ohne die Suche durch die ganze
        // Medienliste pro Kachel.
        .screenFrameProbe(active: file.id == selectedFileIDs.first) {
            tileFrames.set($0, for: file.id)
        }
    }

    // MARK: - Filtern und Sortieren

    /// Schränkt gerade irgendetwas ein? (Suche, Fach oder Art)
    private var hasActiveFilters: Bool {
        categoryFilter != nil || kindFilter != nil || hasActiveSearch
    }

    private func resetFilters() {
        searchText = ""
        categoryFilter = nil
        kindFilter = nil
    }

    // MARK: - Kopf (Suche, Fächer-Leiste, Art-Filter, Sortierung, Import)
    //
    // ⚠️ REIHENFOLGE: Werkzeugzeile (Suche/Sortierung/Import) → FÄCHER-LEISTE →
    // Art-Filter. Die Fächer sind die gröbste Einteilung und stehen deshalb
    // über den Filtern; die Werkzeuge bleiben ganz oben, weil sie den ganzen
    // Tab bedienen.
    private func header(
        total: Int,
        shown: Int,
        kindCounts: [MediaFileKind: Int],
        categoryCounts: [MediaCategory: Int]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Suchen...", text: $searchText)
                        // NEU (YouTube-Suche): Enter sucht weiter – aber nur,
                        // wenn im eigenen Bestand nichts zu finden ist.
                        .onSubmit {
                            guard !hasLibraryMatchesForSearch else { return }
                            openExternalSearch()
                        }
                        .textFieldStyle(.plain)
                        .focused(isSearchFieldFocused)
                }
                .padding(6)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Spacer()

                Menu {
                    ForEach(MediaSortOrder.allCases) { order in
                        Button {
                            sortOrder = order
                        } label: {
                            if order == sortOrder {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                } label: {
                    Label(sortOrder.title, systemImage: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    importViaOpenPanel()
                } label: {
                    Label("Importieren", systemImage: "plus")
                }
            }

            categoryBar(total: total, counts: categoryCounts)

            HStack(spacing: 10) {
                // Art-Filter MIT Anzahl – im Medien-Bereich ist das die
                // wichtigste Einschränkung überhaupt ("zeig mir nur die
                // Videos").
                Picker("", selection: $kindFilter) {
                    Text("Alle \(total)").tag(MediaFileKind?.none)
                    ForEach(MediaFileKind.allCases) { kind in
                        Text("\(kind.title) \(kindCounts[kind] ?? 0)").tag(MediaFileKind?.some(kind))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                if shown != total {
                    Text("\(shown) von \(total)")
                        .font(.appFont(size: 11))
                        .foregroundStyle(.secondary)
                }

                if hasActiveFilters {
                    Button("Filter zurücksetzen") { resetFilters() }
                        .font(.appFont(size: 12))
                }
            }
        }
        .padding(12)
    }

    // MARK: - Fächer-Leiste

    /// Die Ablagefächer als waagerechte Leiste – und jedes Fach ist ein
    /// ABLEGEZIEL.
    ///
    /// ⚠️ WARUM WAAGRECHT SCROLLBAR: Die Leiste wächst mit jedem Fach
    /// (`MediaCategory`), und ein schmaleres Fenster darf sie nicht
    /// zerdrücken – lieber seitlich schieben. Versteckte Balken, weil die
    /// Leiste ohne Mausrad-Bewegung sonst dauerhaft einen grauen Streifen
    /// zeigt.
    private func categoryBar(total: Int, counts: [MediaCategory: Int]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                allCategoriesChip(total: total)
                ForEach(MediaCategory.allCases) { category in
                    categoryChip(category, count: counts[category] ?? 0)
                }
            }
            // Etwas Rand, damit die Umrandung eines hervorgehobenen Faches
            // (beim Ziehen) nicht an der Kante abgeschnitten wird.
            .padding(.vertical, 2)
            .padding(.horizontal, 1)
        }
        .scrollIndicators(.hidden)
    }

    /// „Alle" – kein Ablegeziel: „Alle" ist keine Ablage, sondern die
    /// Aufhebung der Auswahl.
    private func allCategoriesChip(total: Int) -> some View {
        let isSelected = categoryFilter == nil
        return Button {
            categoryFilter = nil
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "circle.grid.2x2")
                    .font(.system(size: 11))
                Text("Alle")
                    .font(.appFont(size: 11.5))
                Text("\(total)")
                    .font(.appFont(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Color.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.1))
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Ein Fach: Symbol, Name, Anzahl – und ein Ablegeziel.
    private func categoryChip(_ category: MediaCategory, count: Int) -> some View {
        let isSelected = categoryFilter == category
        let isDropTarget = dropTargetCategory == category
        let tint = LibraryBadgeStyling.categoryColor(category)

        return Button {
            // Erneuter Klick auf das gewählte Fach hebt die Auswahl auf – man
            // muss nicht erst zu „Alle" zurückfahren, um wieder alles zu sehen.
            categoryFilter = isSelected ? nil : category
        } label: {
            HStack(spacing: 5) {
                Image(systemName: category.symbolName)
                    .font(.system(size: 11))
                Text(category.title)
                    .font(.appFont(size: 11.5))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.appFont(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Color.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(fillColor(isSelected: isSelected, isDropTarget: isDropTarget, tint: tint))
            )
            // Beim Ziehen ein deutlicher Rahmen: Man soll sehen, WOHIN die
            // Datei fällt, bevor man loslässt.
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(tint, lineWidth: isDropTarget ? 2 : 0)
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(category.hint)\n\nDateien hierher ziehen, um sie in dieses Fach zu legen.")
        .onDrop(of: [UTType.fileURL], isTargeted: dropBinding(for: category)) { providers in
            handleCategoryDrop(providers: providers, into: category)
        }
    }

    private func fillColor(isSelected: Bool, isDropTarget: Bool, tint: Color) -> Color {
        if isSelected { return tint.opacity(0.85) }
        return Color.secondary.opacity(isDropTarget ? 0.26 : 0.1)
    }

    /// Ein Schalter je Fach für `.onDrop(isTargeted:)` – `onDrop` will ein
    /// `Binding<Bool>`, und es gibt nur EINEN `dropTargetCategory`-Wert.
    private func dropBinding(for category: MediaCategory) -> Binding<Bool> {
        Binding(
            get: { dropTargetCategory == category },
            set: { isTargeted in
                if isTargeted {
                    dropTargetCategory = category
                } else if dropTargetCategory == category {
                    dropTargetCategory = nil
                }
            }
        )
    }

    // MARK: - Ziehen auf ein Fach

    /// Legt hereingezogene Dateien in ein Fach – der Kern dieser Überarbeitung.
    ///
    /// ⚠️ ZWEI FÄLLE IN EINEM HANDGRIFF, und beide sind gewollt:
    ///  1. Eine Datei aus der Bibliothek SELBST (der Normalfall): Sie liegt
    ///     schon im Media-Ordner, wird also nur einsortiert.
    ///  2. Eine Datei von außen (Finder): Sie wird importiert UND gleich ins
    ///     gewählte Fach gelegt – „das hier ist ein Meme" ist genau die
    ///     Information, die man beim Hereinziehen schon hat. Sie dafür erst
    ///     importieren und dann noch einmal einzeln einsortieren zu müssen,
    ///     wäre die unnötige Hälfte der Arbeit.
    ///
    /// Unterschieden wird über den DATEINAMEN: Was schon als
    /// Bibliothekseintrag existiert, ist Fall 1 (siehe `file.fileName`).
    ///
    /// ⚠️ Der innere Ablegepunkt gewinnt gegen den äußeren `onDrop` des
    /// ganzen Tabs (der importiert nur) – deshalb landet ein Finder-Drop auf
    /// einem Fach nicht doppelt.
    private func handleCategoryDrop(providers: [NSItemProvider], into category: MediaCategory) -> Bool {
        guard !providers.isEmpty else { return false }

        // BUGFIX (Datenrennen): genau wie in `handleDrop` unten – die
        // `loadObject`-Rückrufe können parallel auf unterschiedlichen Threads
        // laufen, ein unsynchronisiertes `append` würde Einträge verlieren.
        let lock = NSLock()
        var resolvedURLs: [URL] = []
        let group = DispatchGroup()

        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    resolvedURLs.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            guard !resolvedURLs.isEmpty else { return }
            lastCategoryDropAt = Date()
            assign(urls: resolvedURLs, to: category)
        }

        return true
    }

    /// Sortiert bekannte Dateien ein und importiert unbekannte – danach liegen
    /// ALLE im gewählten Fach.
    private func assign(urls: [URL], to category: MediaCategory) {
        let names = Set(urls.map(\.lastPathComponent))
        let knownIDs = libraryManager.library.mediaAssets
            .filter { names.contains($0.fileName) }
            .map(\.id)
        let unknownURLs = urls.filter { url in
            !libraryManager.library.mediaAssets.contains { $0.fileName == url.lastPathComponent }
        }

        if !knownIDs.isEmpty {
            libraryManager.setMediaCategory(ids: knownIDs, category: category)
        }
        guard !unknownURLs.isEmpty else { return }

        Task {
            // ⚠️ Über den ID-VERGLEICH vor/nach dem Import, nicht über die
            // Dateinamen: Bei einer Namenskollision bekommt die kopierte Datei
            // ein UUID-Präfix (siehe `FileSystemService.copyFile`) – über den
            // Namen wäre sie danach nicht mehr zuzuordnen.
            let idsBefore = Set(libraryManager.library.mediaAssets.map(\.id))
            _ = await libraryManager.importMediaFiles(sourceURLs: unknownURLs)
            let newIDs = libraryManager.library.mediaAssets.map(\.id).filter { !idsBefore.contains($0) }
            guard !newIDs.isEmpty else { return }
            libraryManager.setMediaCategory(ids: newIDs, category: category)
            // Das Fach auch ANZEIGEN: Sonst hätte man gerade eine Datei
            // einsortiert, die im Raster nirgends zu sehen ist – die
            // verwirrendste mögliche Rückmeldung.
            categoryFilter = category
        }
    }

    // MARK: - Leerzustand

    private func emptyState(hasFiles: Bool) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "film.stack")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(hasFiles ? "Keine Treffer für die aktuellen Filter" : "Noch keine Dateien importiert")
                .font(.appFont(size: 13))
                .foregroundStyle(.secondary)
            if !hasFiles {
                Text("Dateien hierher ziehen oder über „Importieren“ hinzufügen")
                    .font(.appFont(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Import ("+"-Button)

    private func importViaOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        // Kein `allowedContentTypes` – anders als bei `SoundLibraryView`
        // (dort auf `.audio` beschränkt) sind im "Medien"-Tab bewusst
        // BELIEBIGE Dateitypen erlaubt (siehe
        // `MediaLibraryManager.importMediaFiles`).
        panel.message = "Medien-Dateien importieren"

        guard panel.runModal() == .OK else { return }
        performImport(sourceURLs: panel.urls)
    }

    /// NEU: Gemeinsamer Import-Weg für den „+"-Button UND für Drag & Drop.
    ///
    /// Vorher wurde das Ergebnis von `importMediaFiles` an beiden Stellen
    /// einfach verworfen. Da der Medien-Import als einziger keine
    /// Duplikat-Prüfung hatte, blieb damit unbemerkt, dass eine bereits
    /// vorhandene Datei ein zweites Mal kopiert wurde (das gemeldete
    /// Verhalten: „das Draggen von Medien erzeugt Kopien der Originale“).
    /// Jetzt wird gemeldet, was übersprungen wurde – mit derselben
    /// Formulierung und demselben Hinweisfenster wie in `SoundLibraryView`.
    private func performImport(sourceURLs: [URL]) {
        Task {
            let result = await libraryManager.importMediaFiles(sourceURLs: sourceURLs)
            // NEU (Einstellungen-Ausbau): Die Rückmeldung lässt sich
            // abschalten (siehe `LibrarySettings.showImportSummary`).
            // Übersprungene Dateien werden aber IMMER gemeldet – das ist
            // keine Statistik, sondern die Erklärung dafür, warum eine
            // gerade hereingezogene Datei nicht erscheint.
            let reportsSummary = AppSettingsStore.shared.data.library.showImportSummary
            if result.duplicateCount > 0, reportsSummary {
                duplicateAlertMessage = result.duplicateCount == 1
                    ? "1 Datei war bereits in der Bibliothek und wurde übersprungen."
                    : "\(result.duplicateCount) Dateien waren bereits in der Bibliothek und wurden übersprungen."
                showingDuplicateAlert = true
            }
        }
    }

    // MARK: - Auswahl und Vorschau

    /// Die erste markierte Datei (`nil` = keine Auswahl). Wird über die ID
    /// gesucht statt die Datei zu speichern: Ändert sich der Titel einer
    /// Datei, bleibt die Auswahl dadurch trotzdem gültig.
    ///
    /// Für Vorschau (Leertaste) und Lösch-Rückfrage genügt die erste – beides
    /// sind Einzelaktionen.
    private var selectedFile: MediaFile? {
        guard let firstID = selectedFileIDs.first else { return nil }
        return libraryManager.library.mediaAssets.first { $0.id == firstID }
    }

    // MARK: - Suche nach draußen (NEU, 2026-10-02)

    /// Steht gerade ein Suchbegriff im Feld?
    private var hasActiveSearch: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Öffnet die aktuelle Suche im Standardbrowser.
    private func openExternalSearch() {
        ExternalSearchService.open(query: searchText)
    }

    /// Gibt es im eigenen Bestand Treffer für die aktuelle Suche?
    ///
    /// Bewusst hier gerechnet und nicht in `body` zwischengespeichert: Diese
    /// Frage stellt sich nur beim Drücken von Enter, also höchstens einmal pro
    /// Suche – dafür lohnt kein zusätzlicher Zustand, der mit dem Raster
    /// synchron gehalten werden müsste.
    private var hasLibraryMatchesForSearch: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.contains { file in
            (kindFilter == nil || MediaFileKind.from(fileName: file.fileName) == kindFilter)
                && (query.isEmpty || MediaAssetListCache.matches(file, text: query))
        }
    }

    // MARK: - Auswahl per Klick

    /// Wählt eine Kachel aus – mit ⇧ als Bereich ab dem Anker, mit ⌘ als
    /// Umschalter, ohne Modifizierer als Einzelauswahl.
    ///
    /// ⚠️ WARUM `NSEvent.modifierFlags`: `MediaFileTileView` meldet nur „es
    /// wurde geklickt" (siehe dessen `onSelect`). Die Tastenmodifizierer
    /// lassen sich zur Laufzeit aus dem laufenden Ereignis lesen – die Kachel
    /// muss den Klick dafür nicht selbst auswerten und bleibt unverändert.
    private func selectFile(_ file: MediaFile, in visible: [MediaFile]) {
        let flags = NSEvent.modifierFlags

        if flags.contains(.shift),
           let anchorID = lastClickedFileID,
           let anchorIndex = visible.firstIndex(where: { $0.id == anchorID }),
           let targetIndex = visible.firstIndex(where: { $0.id == file.id }) {
            let bounds = anchorIndex <= targetIndex ? anchorIndex...targetIndex : targetIndex...anchorIndex
            selectedFileIDs = OrderedSelection(bounds.map { visible[$0].id })
            return
        }

        if flags.contains(.command) {
            if selectedFileIDs.contains(file.id) {
                selectedFileIDs.remove(file.id)
            } else {
                selectedFileIDs.insert(file.id)
            }
            lastClickedFileID = file.id
            return
        }

        selectedFileIDs = OrderedSelection([file.id])
        lastClickedFileID = file.id
    }

    // MARK: - Mehrfach-Umbenennen

    /// Öffnet das Blatt für die aktuelle Auswahl – nur wenn die angeklickte
    /// Kachel dazugehört und wirklich mehrere markiert sind.
    private func startMultiRename(clicked file: MediaFile) {
        guard selectedFileIDs.count > 1, selectedFileIDs.contains(file.id) else { return }

        let files = selectedFileIDs.ordered.compactMap { id in
            libraryManager.library.mediaAssets.first { $0.id == id }
        }
        guard files.count > 1 else { return }

        filesPendingMultiRename = files
        isMultiRenameSheetPresented = true
    }

    /// NEU (Gemischt-Prinzip): Öffnet das Bearbeiten-Blatt für die markierten
    /// Dateien – gleiches Muster wie `startMultiRename`.
    private func startMultiEdit(clicked file: MediaFile) {
        guard selectedFileIDs.count > 1, selectedFileIDs.contains(file.id) else { return }

        let files = selectedFileIDs.ordered.compactMap { id in
            libraryManager.library.mediaAssets.first { $0.id == id }
        }
        guard files.count > 1 else { return }

        filesPendingMultiEdit = files
        isMultiEditSheetPresented = true
    }

    /// Schreibt die neuen Namen – `MediaLibraryManager.renameMediaFile`
    /// benennt dabei auch die DATEI um (Endung bleibt, siehe
    /// `FileSystemService.renameFile`).
    ///
    /// Die bisherigen Namen kommen aus den DATEINAMEN, nicht aus den Titeln:
    /// Nur dort steht die Endung, und nur die bestimmt den echten Dateinamen.
    private func applyMultiRename(baseName: String) {
        let existingNames = filesPendingMultiRename.map(\.fileName)
        let newNames = MultiRenamePlanner.newNames(base: baseName, existing: existingNames)

        // NEU (⌘Z, 2026-10-02): Die ganze Umbenennung ist EIN Schritt. Der
        // Titel wird VOR der Schleife gesetzt; zusammengefasst wird automatisch,
        // weil alle Schreibvorgänge in dieselbe Runloop-Runde fallen (siehe
        // `UndoService.scheduleSeal`).
        UndoService.shared.describe("Umbenennen (\(filesPendingMultiRename.count) Dateien)")
        for (file, newName) in zip(filesPendingMultiRename, newNames) {
            libraryManager.renameMediaFile(id: file.id, newTitle: newName)
        }
        filesPendingMultiRename = []
    }

    /// Text der Lösch-Rückfrage: bei Mehrfachauswahl mit Anzahl statt eines
    /// einzelnen Titels – sonst stünde dort nur eine der betroffenen Dateien.
    private var deleteConfirmationMessage: String {
        selectedFileIDs.count > 1
            ? "\(selectedFileIDs.count) Dateien werden in den Papierkorb gelegt."
            : "„\(mediaFileToDelete?.title ?? "")“ wird in den Papierkorb gelegt."
    }

    /// NEU (Leertaste): Vorschau für die Auswahl – sonst wie bisher die
    /// laufende Wiedergabe anhalten.
    private func handleSpaceKey() {
        guard let selectedFile else {
            AudioPlaybackService.shared.pause()
            return
        }
        let url = FileSystemService.shared.mediaFileURL(fileName: selectedFile.fileName)
        // Das gemeldete Kachel-Rechteck wandert mit: Nur damit kann die
        // Vorschau aus der Datei heraus aufwachsen (siehe
        // `QuickLookController`).
        QuickLookController.shared.toggle(url, sourceFrameOnScreen: tileFrames.rect(for: selectedFile.id))
    }

    /// Darf die Leertaste gerade etwas tun? Im Suchfeld mit Text muss sie
    /// weiterhin ein Leerzeichen eingeben.
    private var canUseSpaceKey: Bool {
        if isSearchFieldFocused.wrappedValue, !searchText.isEmpty { return false }
        return selectedFile != nil || AudioPlaybackService.shared.isPlaying
    }

    // MARK: - Löschen

    /// NEU (Feature „Überall mit ⌘⌫ löschen"): Meldet dem Verteiler, ob in
    /// diesem Tab gerade eine Datei ausgewählt ist und wie sie zu löschen
    /// wäre. `withConfirmation` entscheidet nur über die Rückfrage – ⌘⌫
    /// fragt nach, ⇧⌘⌫ löscht sofort.
    private func syncDeleteTarget() {
        deleteController.update(
            .media,
            count: selectedFileIDs.count,
            // NEU (Wunsch 2026-10-02): Die Eingabetaste benennt die markierte
            // Datei direkt in der Kachel um.
            rename: { renamingFileID = selectedFileIDs.first }
        ) { withConfirmation in
            guard !selectedFileIDs.isEmpty else { return }
            if withConfirmation {
                mediaFileToDelete = selectedFile
                showingDeleteMediaConfirm = true
            } else {
                deleteSelectedMediaFile()
            }
        }
    }

    /// Der gemeinsame Kern von Rückfrage und Tastenkürzel: entfernt die
    /// markierten Dateien von der Festplatte und aus der Bibliothek.
    ///
    /// GEÄNDERT (2026-09-30): Es werden ALLE markierten Dateien entfernt
    /// (vorher nur die eine ausgewählte), und die Dateien wandern in den
    /// Papierkorb statt endgültig gelöscht zu werden (siehe
    /// `FileSystemService.deleteMediaFile`).
    private func deleteSelectedMediaFile() {
        let ids = selectedFileIDs.ordered
        guard !ids.isEmpty else { return }
        // GEÄNDERT (⌘Z, 2026-10-02): EIN Aufruf für die ganze Auswahl statt
        // einer Schleife über die Einzel-Löschung – nur so holt EIN ⌘Z auch
        // wieder die ganze Auswahl zurück.
        libraryManager.deleteMediaFiles(ids: ids)
        selectedFileIDs.removeAll()
    }

    // MARK: - Import (Drag & Drop)

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }

        // Siehe `lastCategoryDropAt`: Ein Drop, der schon von einem Fach
        // angenommen wurde, ist hier nicht mehr zu behandeln – sonst entstünde
        // eine zweite Kopie im Media-Ordner.
        guard Date().timeIntervalSince(lastCategoryDropAt) > 0.5 else { return true }

        // BUGFIX (Datenrennen): Die `loadObject`-Completion-Handler können
        // parallel auf unterschiedlichen Threads laufen. Ein
        // unsynchronisiertes `resolvedURLs.append` (Array ist nicht
        // thread-sicher) konnte dabei Einträge verlieren oder abstürzen –
        // ein kurzer `NSLock` um den Append behebt das.
        let lock = NSLock()
        var resolvedURLs: [URL] = []
        let group = DispatchGroup()

        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    resolvedURLs.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            guard !resolvedURLs.isEmpty else { return }
            performImport(sourceURLs: resolvedURLs)
        }

        return true
    }
}
