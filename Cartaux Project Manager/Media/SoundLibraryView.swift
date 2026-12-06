import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// NEU (Sortierung, 2026-09-29): Reihenfolge der Musik-/Soundeffekt-Liste.
///
/// Aufbau und Optik bewusst identisch zu `MediaSortOrder` im Medien-Tab
/// (gleiche Titel-Form, gleiches Symbol im Menü) – die beiden Listen sollen
/// sich nicht unterschiedlich anfühlen.
///
/// Die Wunschordnung „Zuletzt hinzugefügt" stützt sich auf
/// `SoundFile.dateAdded`. Dieses Feld gibt es schon länger (es wird beim
/// Import gesetzt und beim Laden mit einem Rückfallwert gelesen, siehe
/// `MediaLibraryTypes.swift`) – es musste also NICHTS am Datenmodell
/// geändert werden, und alte Bibliotheksdateien bleiben lesbar.
///
/// NICHT dabei: „Länge" und „BPM". Beide sind zwar im Modell vorhanden,
/// aber häufig noch leer – ein Track ohne berechnete Waveform hat keine
/// Dauer, und BPM ist ein reines Metadaten-Feld. Ein Sortieren danach
/// würde die halbe Liste ans Ende werfen und beim Umschalten wie ein
/// Fehler aussehen.
enum SoundSortOrder: String, CaseIterable, Identifiable {
    /// `dateAdded` absteigend – die zuletzt importierten Tracks zuerst.
    case newest
    /// `dateAdded` aufsteigend. Entspricht der Reihenfolge, in der die
    /// Tracks importiert wurden – und damit dem Zustand VOR dieser
    /// Erweiterung. Deshalb ist das auch der Standard (siehe
    /// `soundSortOrder`), damit sich beim Aktualisieren nichts von selbst
    /// umsortiert.
    case oldest
    case name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest: return "Zuletzt hinzugefügt"
        case .oldest: return "Zuerst hinzugefügt"
        case .name: return "Titel (A–Z)"
        }
    }
}

/// NEU (Bibliothek-Feature, Phase 10): Gemeinsame Listen-Ansicht für die
/// Tabs "Musik" und "Soundeffekte" (siehe `MediaLibraryRootView`) –
/// unterschieden ausschließlich über `category`, exakt wie in den
/// Grundsatzentscheidungen gefordert (gleiches Modell/gleiche View,
/// erspart doppelten Such-/Filter-/Waveform-Code).
struct SoundLibraryView: View {
    @Environment(MediaLibraryManager.self) private var libraryManager

    let category: SoundFileCategory

    @State private var searchText = ""
    @State private var selectedGenres: Set<String> = []
    @State private var selectedMoods: Set<String> = []
    @State private var selectedKeys: Set<String> = []
    @State private var minBPMText = ""
    @State private var maxBPMText = ""
    // NEU (Copyright-Filter): Anders als Genre/Stimmung/Tonart (Mengen aus
    // beliebig vielen Freitext-Werten) ist "Copyright" ein reines
    // Ja/Nein-Feld (siehe `SoundFile.isCopyrighted`) – dafür reicht kein
    // `Set<String>`-Mehrfachauswahl-Menü wie bei den anderen Filtern,
    // sondern ein simpler Drei-Zustands-Filter (Alle / nur Copyright /
    // nur ohne Copyright). Eigenes kleines Enum statt `Bool?`, damit die
    // drei Zustände im Menü unten selbsterklärend benannt sind, statt
    // `nil`/`true`/`false` an der Aufrufstelle interpretieren zu müssen.
    private enum CopyrightFilterOption: String, CaseIterable, Identifiable {
        case all = "Alle"
        case copyrightedOnly = "Nur mit Copyright"
        case notCopyrightedOnly = "Nur ohne Copyright"
        var id: String { rawValue }
    }
    @State private var copyrightFilter: CopyrightFilterOption = .all

    /// NEU (Sortierung, 2026-09-29): Gewählte Reihenfolge der Liste.
    ///
    /// GEÄNDERT gegenüber dem Medien-Tab: dort ist die Sortierung ein
    /// `@State` (also nach jedem Tab-Wechsel wieder auf Anfang). Hier liegt
    /// sie in `@AppStorage`, damit sie einen Neustart übersteht – wer seine
    /// frisch importierten Tracks oben haben will, will das auch morgen
    /// noch. Der Schlüssel ist fest verdrahtet; das Muster gibt es im
    /// Programm schon (`dashboardEarningsPeriod`).
    ///
    /// Standard `.oldest` = Import-Reihenfolge = unveränderte Optik.
    @AppStorage("soundLibrarySortOrder") private var soundSortOrder: SoundSortOrder = .oldest

    @State private var isDropTargeted = false
    @State private var showingDuplicateAlert = false
    @State private var duplicateAlertMessage = ""
    // GEÄNDERT (Bugfix, Type-to-Search im Bibliothek-Modus): Kein lokales
    // `@FocusState` mehr – ein rein lokales wäre von `ContentView` aus gar
    // nicht erreichbar gewesen. `ContentView` hält EIN gemeinsames
    // `@FocusState` für alle drei Bibliothek-Detail-Views (diese hier,
    // zweimal für Musik/Soundeffekte, sowie `MediaAssetsView` für
    // Medien) und reicht dessen Binding hier als normalen Parameter
    // herein – dadurch kann `ContentView` das Suchfeld aktiv fokussieren,
    // sobald in den Bibliothek-Modus gewechselt oder zwischen den drei
    // Tabs umgeschaltet wird (siehe `ContentView.focusLibrarySearchField()`).
    // Gleiches Muster wie `TypeToFocusSearchModifier.isSearchFieldFocused`
    // – auch dort ein reiner, nicht-@State-gewrappter
    // `FocusState<Bool>.Binding`-Parameter.
    var isSearchFieldFocused: FocusState<Bool>.Binding
    // NEU (Bugfix, Type-to-Search): Eigenes `@FocusState` für die beiden
    // BPM-Felder im Header – vorher hatten sie GAR KEIN Focus-Tracking,
    // weshalb `TypeToFocusSearchModifier` eine Eingabe dort fälschlich als
    // "irgendwo in der Liste getippt" interpretiert und ins Suchfeld
    // umgeleitet hat. Ein einzelnes Enum-`@FocusState` statt zwei
    // `Bool`-Flags, damit an der Abfragestelle unten (`isSuppressed`)
    // simpel `focusedBPMField != nil` genügt.
    private enum BPMField: Hashable { case min, max }
    @FocusState private var focusedBPMField: BPMField?
    // NEU (Bugfix, Type-to-Search): Wird von `SoundFileRowView` über ihr
    // `isEditorSheetPresented`-Binding gesetzt, sobald IRGENDEINE Zeile
    // ihr Bearbeiten-Sheet zeigt – auf macOS bleibt `.onKeyPress` der
    // dahinterliegenden `List` sonst trotz offenem Sheet aktiv (bekanntes
    // SwiftUI/AppKit-Verhalten), wodurch Tippen im Editor bisher
    // zusätzlich die Bibliothek-Suche ausgelöst hat.
    @State private var isEditorSheetPresented = false
    /// NEU (Mehrfachauswahl, 2026-09-30): markierte Zeilen in
    /// MARKIERUNGSREIHENFOLGE – die Nummern beim Umbenennen folgen ihr –
    /// sowie der Anker für die ⇧-Bereichsauswahl.
    ///
    /// Die Auswahl gilt bewusst nur für DIESE Kategorie: Musik und
    /// Soundeffekte sind zwei getrennte Listen, eine gemeinsame Nummerierung
    /// über beide hinweg wäre nicht nachvollziehbar.
    @State private var selectedSoundIDs = OrderedSelection<UUID>()
    /// NEU (Wunsch 2026-10-02): Welche Zeile gerade umbenannt wird (siehe
    /// `MediaAssetsView.renamingFileID` für die Begründung – der Umbenennen-
    /// Modus muss von außen startbar sein, weil die Eingabetaste nur die
    /// Auswahl kennt).
    @State private var renamingSoundID: UUID?
    @State private var lastClickedSoundID: UUID?
    /// NEU (Mehrfach-Umbenennen): die markierten Zeilen, solange das Blatt
    /// offen ist.
    @State private var soundsPendingMultiRename: [SoundFile] = []
    @State private var isMultiRenameSheetPresented = false
    /// NEU (Gemischt-Prinzip): die markierten Zeilen für das gemeinsame
    /// Bearbeiten, solange das Blatt offen ist.
    @State private var soundsPendingMultiEdit: [SoundFile] = []
    @State private var isMultiEditSheetPresented = false

    // NEU (⌘⌫ und ⌘Z, 2026-10-02): Bisher gab es zum Löschen in dieser Liste
    // NUR das Kontextmenü der einzelnen Zeile – ohne Tastenkürzel und ohne
    // Weg für eine Mehrfachauswahl. Beides kommt hier dazu.
    @State private var showingDeleteConfirm = false
    /// NEU: Diese View existiert ZWEIMAL (Musik und Soundeffekte) und beide
    /// melden sich unter demselben Bereich `.soundLibrary` an. Beim
    /// Tab-Wechsel kann die neue View erscheinen, BEVOR die alte ver-
    /// schwindet – ohne diese eigene Kennung würde das Abmelden der alten
    /// die gerade erst gesetzte Anmeldung der neuen wieder löschen (⌘⌫ wäre
    /// dann im neuen Tab wirkungslos, bis man die Auswahl ändert).
    @State private var deleteRegistrationID = UUID()
    /// NEU: Der Verteiler für die Lösch-Kürzel – siehe
    /// `KeyboardActionController`.
    @Environment(KeyboardActionController.self) private var deleteController

    /// Alle Tracks dieser Kategorie, UNGEFILTERT – Basis sowohl für die
    /// gefilterte Liste unten als auch für die verfügbaren Filter-Werte
    /// (siehe `availableGenres` etc.), damit die Filter-Menüs beim
    /// aktiven Filtern nicht ihre eigenen Optionen "wegfiltern".
    private var files: [SoundFile] {
        libraryManager.library.soundFiles(for: category)
    }

    /// GEÄNDERT (Performance): Die verfügbaren Filter-Werte
    /// (Genre/Stimmung/Tonart) werden nicht mehr hier als Computed
    /// Properties gepflegt, sondern EINMAL pro Render in `body` berechnet
    /// und an `header(availableGenres:...)` durchgereicht – siehe dort.
    private var minBPM: Int? { Int(minBPMText) }
    private var maxBPM: Int? { Int(maxBPMText) }

    // NEU (Performance-Überarbeitung): Nur die Platzhalter DIESER
    // Kategorie – Musik- und Soundeffekt-Tab teilen sich
    // `pendingSoundImports`, filtern hier aber jeweils auf ihre eigene
    // Kategorie, exakt wie bei `files` oben.
    private var pendingImports: [MediaLibraryManager.PendingSoundImport] {
        libraryManager.pendingSoundImports.filter { $0.category == category }
    }

    private var filteredFiles: [SoundFile] {
        // GEÄNDERT (Sortierung, 2026-09-29): Erst filtern, dann sortieren.
        // Die Reihenfolge der beiden Schritte ist nicht beliebig – ein
        // Filter wirft Einträge weg, das darf die Reihenfolge der übrigen
        // nicht beeinflussen; umgekehrt würde ein Sortieren vor dem Filtern
        // dieselbe Arbeit auf der ganzen Bibliothek verrichten, auch wenn
        // am Ende nur zwei Zeilen übrig bleiben.
        sortedFiles(
            files.filter { file in
                matchesSearch(file) &&
                matchesFilterSet(selectedGenres, values: file.genres) &&
                matchesFilterSet(selectedMoods, values: file.moods) &&
                matchesFilterSet(selectedKeys, value: file.key) &&
                matchesBPMRange(file.bpm) &&
                matchesCopyrightFilter(file.isCopyrighted)
            }
        )
    }

    /// NEU (Sortierung, 2026-09-29): Bringt die gefilterten Tracks in die
    /// gewählte Reihenfolge – siehe `SoundSortOrder`.
    ///
    /// Bewusst ein freies `sorted { }` und KEIN `sort()`: Die übergebene
    /// Liste ist eine Kopie aus dem Modell, aber `sort()` würde dennoch an
    /// der Falschen Stelle eine Veränderung nahelegen. `sorted` baut eine
    /// neue Liste und lässt das Modell in Ruhe.
    private func sortedFiles(_ files: [SoundFile]) -> [SoundFile] {
        switch soundSortOrder {
        case .newest:
            return files.sorted { $0.dateAdded > $1.dateAdded }
        case .oldest:
            return files.sorted { $0.dateAdded < $1.dateAdded }
        case .name:
            // `localizedStandardCompare` statt `<`: Nur damit stehen „Track 2"
            // vor „Track 10" und Umlaute an der Stelle, an der man sie
            // erwartet. Ein reiner Zeichenketten-Vergleich sortiert „10"
            // vor „2".
            return files.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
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

    // MARK: - Auswahl und Mehrfach-Umbenennen (NEU, 2026-09-30)

    /// Wählt eine Zeile aus – mit ⇧ als Bereich ab dem Anker, mit ⌘ als
    /// Umschalter, ohne Modifizierer als Einzelauswahl.
    ///
    /// ⚠️ WARUM `NSEvent.modifierFlags`: `SoundFileRowView` meldet nur „es
    /// wurde geklickt" (siehe dessen `onSelect`). Die Tastenmodifizierer
    /// lassen sich zur Laufzeit aus dem laufenden Ereignis lesen – die Zeile
    /// muss den Klick dafür nicht selbst auswerten.
    private func selectSound(_ sound: SoundFile, in visible: [SoundFile]) {
        let flags = NSEvent.modifierFlags

        if flags.contains(.shift),
           let anchorID = lastClickedSoundID,
           let anchorIndex = visible.firstIndex(where: { $0.id == anchorID }),
           let targetIndex = visible.firstIndex(where: { $0.id == sound.id }) {
            let bounds = anchorIndex <= targetIndex ? anchorIndex...targetIndex : targetIndex...anchorIndex
            selectedSoundIDs = OrderedSelection(bounds.map { visible[$0].id })
            return
        }

        if flags.contains(.command) {
            if selectedSoundIDs.contains(sound.id) {
                selectedSoundIDs.remove(sound.id)
            } else {
                selectedSoundIDs.insert(sound.id)
            }
            lastClickedSoundID = sound.id
            return
        }

        selectedSoundIDs = OrderedSelection([sound.id])
        lastClickedSoundID = sound.id
    }

    /// Öffnet das Blatt für die markierten Zeilen – nur wenn die angeklickte
    /// dazugehört und wirklich mehrere markiert sind.
    private func startMultiRename(clicked sound: SoundFile) {
        guard selectedSoundIDs.count > 1, selectedSoundIDs.contains(sound.id) else { return }

        let sounds = selectedSoundIDs.ordered.compactMap { id in
            files.first { $0.id == id }
        }
        guard sounds.count > 1 else { return }

        soundsPendingMultiRename = sounds
        isMultiRenameSheetPresented = true
    }

    /// Öffnet das Bearbeiten-Blatt für die markierten Zeilen – dort gilt das
    /// Gemischt-Prinzip (siehe `SoundFileMetadataEditorView`).
    private func startMultiEdit(clicked sound: SoundFile) {
        guard selectedSoundIDs.count > 1, selectedSoundIDs.contains(sound.id) else { return }

        let sounds = selectedSoundIDs.ordered.compactMap { id in
            files.first { $0.id == id }
        }
        guard sounds.count > 1 else { return }

        soundsPendingMultiEdit = sounds
        isMultiEditSheetPresented = true
    }

    /// Schreibt die neuen Namen – `MediaLibraryManager.renameSoundFile`
    /// benennt dabei auch die DATEI um (Endung bleibt, siehe
    /// `FileSystemService.renameFile`).
    ///
    /// Die bisherigen Namen kommen aus den DATEINAMEN, nicht aus den Titeln:
    /// Nur dort steht die Endung, und nur die bestimmt den echten Dateinamen.
    private func applyMultiRename(baseName: String) {
        let existingNames = soundsPendingMultiRename.map(\.fileName)
        let newNames = MultiRenamePlanner.newNames(base: baseName, existing: existingNames)

        // NEU (⌘Z, 2026-10-02): Die ganze Umbenennung ist EIN Schritt. Der
        // Titel wird VOR der Schleife gesetzt; zusammengefasst wird automatisch,
        // weil alle Schreibvorgänge in dieselbe Runloop-Runde fallen (siehe
        // `UndoService.scheduleSeal`). Das Wiederholen läuft ohne Zutun über den
        // gemerkten Zustand danach.
        UndoService.shared.describe("Umbenennen (\(soundsPendingMultiRename.count) Dateien)")
        for (sound, newName) in zip(soundsPendingMultiRename, newNames) {
            libraryManager.renameSoundFile(id: sound.id, category: sound.category, newTitle: newName)
        }
        soundsPendingMultiRename = []
    }

    var body: some View {
        // PERF: Alle abgeleiteten Werte EINMAL pro Render berechnen und an
        // `header`/`emptyState` weiterreichen. Vorher waren das reine
        // Computed Properties, wodurch pro Render u. a. `files` VIER Mal
        // (einmal für sich selbst, dreimal für die verfügbaren
        // Filter-Werte) und `filteredFiles` ZWEI Mal (einmal für den
        // `isEmpty`-Check, einmal für die `ForEach`) komplett über die
        // Bibliothek liefen – bei jedem Keystroke und jedem Filter-Toggle.
        let allFiles = files
        let filtered = filteredFiles
        let pending = pendingImports
        let genres = distinctSortedValues(allFiles.flatMap(\.genres))
        let moods = distinctSortedValues(allFiles.flatMap(\.moods))
        let keys = distinctSortedValues(allFiles.compactMap(\.key))

        VStack(spacing: 0) {
            header(availableGenres: genres, availableMoods: moods, availableKeys: keys)
            Divider()

            // GEÄNDERT (YouTube-Suche, 2026-10-02): Steht ein Suchbegriff im
            // Feld, wird die LISTE gezeigt – auch wenn sie außer dem
            // YouTube-Eintrag leer ist. Sonst stünde dort der leere Zustand,
            // und der Eintrag wäre nicht da, wo man ihn erwartet.
            if filtered.isEmpty && pending.isEmpty && !hasActiveSearch {
                emptyState(hasFiles: !allFiles.isEmpty)
            } else {
                // GEÄNDERT (Performance-Überarbeitung): Platzhalter-Zeilen
                // für noch laufende Importe stehen VOR den echten Tracks –
                // dadurch erscheint ein Import sofort, statt dass die
                // Liste während des Kopierens scheinbar untätig wirkt.
                List {
                    ForEach(pending) { pending in
                        PendingImportRowView(displayName: pending.displayName)
                    }
                    ForEach(filtered) { file in
                        SoundFileRowView(
                            file: file,
                            category: category,
                            isEditorSheetPresented: $isEditorSheetPresented,
                            // NEU (Wunsch 2026-10-02): Der Umbenennen-Modus
                            // liegt jetzt hier – damit kann ihn auch die
                            // Eingabetaste starten.
                            isRenamingTitle: renamingBinding(for: file),
                            // NEU (Mehrfachauswahl): markierte Zeilen werden
                            // hervorgehoben, ein Klick meldet die Auswahl.
                            isSelected: selectedSoundIDs.contains(file.id),
                            onSelect: {
                                selectSound(file, in: filtered)
                            },
                            multiSelectionCount: selectedSoundIDs.count,
                            onMultiRename: {
                                startMultiRename(clicked: file)
                            },
                            onMultiEdit: {
                                startMultiEdit(clicked: file)
                            }
                        )
                    }

                    // NEU (YouTube-Suche): Immer als LETZTER Eintrag, solange
                    // gesucht wird – und als einziger, wenn nichts gefunden
                    // wurde (dann steht er ganz oben).
                    if hasActiveSearch {
                        ExternalSearchRowView(query: searchText) {
                            openExternalSearch()
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        // NEU: Drag & Drop beliebiger Audiodateien aus dem Finder direkt
        // auf die Liste – zusätzlich zum "+"-Button im Header. Bewusst
        // die eingebaute SwiftUI-`.onDrop`-API statt `MultiFileDragHelper`
        // (das ist für internes Reordern/Ziehen innerhalb der App
        // gedacht, nicht für Finder-Drops von außen).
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
        // NEU (⌘⌫, 2026-10-02): Rückfrage für ⌘⌫ – ⇧⌘⌫ löscht sofort.
        // Gleicher Wortlaut wie im Medien-Tab und in der Zeile (dort steht
        // die Begründung für den Hinweis auf den Papierkorb).
        .alert("Track wirklich löschen?", isPresented: $showingDeleteConfirm) {
            Button("Abbrechen", role: .cancel) {}
            Button("Löschen", role: .destructive) { deleteSelectedSounds() }
        } message: {
            Text(deleteConfirmationMessage)
        }
        // NEU (Mehrfach-Umbenennen): dasselbe Blatt wie im Projektbereich und
        // im Medien-Tab – die Nummerierungsregel steht an EINER Stelle
        // (`MultiRenamePlanner`).
        .sheet(isPresented: $isMultiRenameSheetPresented) {
            MultiRenameSheet(
                existing: soundsPendingMultiRename.map(\.fileName),
                onCancel: {
                    soundsPendingMultiRename = []
                    isMultiRenameSheetPresented = false
                },
                onConfirm: { baseName in
                    applyMultiRename(baseName: baseName)
                    isMultiRenameSheetPresented = false
                }
            )
        }
        // NEU (Gemischt-Prinzip): gemeinsames Bearbeiten mehrerer Zeilen.
        .sheet(isPresented: $isMultiEditSheetPresented) {
            SoundFileMetadataEditorView(
                files: soundsPendingMultiEdit,
                category: category
            )
        }
        // NEU: Type-to-Search – siehe TypeToFocusSearchModifier.
        // GEÄNDERT (Bugfix): `isSuppressed` unterdrückt Type-to-Search
        // zusätzlich, solange ein BPM-Feld fokussiert ist ODER ein
        // Bearbeiten-Sheet offen ist – siehe die beiden States oben.
        .typeToFocusSearch(
            text: $searchText,
            isFocused: isSearchFieldFocused,
            isSuppressed: {
                focusedBPMField != nil || isEditorSheetPresented
                    || isMultiRenameSheetPresented || isMultiEditSheetPresented
            }
        )
        // NEU (Leertaste-Pause): Läuft gerade ein Track, pausiert die
        // Leertaste ihn – und zwar mit Vorrang vor JEDER Texteingabe in
        // dieser View, auch vor einem bereits fokussierten Suchfeld.
        // Gleiches Prinzip wie die globalen ⌘C/⌘P/⌘R-Shortcuts in
        // `ContentView` (unsichtbarer `Button` + `.keyboardShortcut(...)`,
        // registriert sich über `performKeyEquivalent` auf Fenster-Ebene
        // und kommt damit VOR der normalen Zeicheneingabe eines
        // fokussierten Textfelds zum Zug) – hier nur ohne Modifier-Taste
        // und bewusst NICHT in `ContentView`, sondern lokal in dieser View
        // platziert: der Button existiert nur, solange man sich überhaupt
        // im "Musik"-/"Soundeffekte"-Tab befindet, sonst würde die
        // Leertaste in JEDEM Textfeld der App (Kundenname, Notizen, ...)
        // verschluckt, sobald im Hintergrund zufällig ein Track läuft.
        // `.disabled(...)`, solange nichts läuft: läuft nichts, bleibt die
        // Leertaste ganz normal nutzbar, um im Suchfeld ein Leerzeichen
        // für eine Mehrwort-Suche einzugeben.
        .background(
            Button("Wiedergabe pausieren") {
                AudioPlaybackService.shared.pause()
            }
            .keyboardShortcut(.space, modifiers: [])
            // BUGFIX (Leertaste-Pause, fehlende Verfeinerung): Läuft ein
            // Track, verschluckte dieser unsichtbare Button bisher AUCH die
            // Leertaste, während das Suchfeld fokussiert war und man gerade
            // eine Mehrwort-Suche tippen wollte – Leerzeichen kamen nie an,
            // stattdessen pausierte die Wiedergabe. Ist das Suchfeld
            // fokussiert UND enthält bereits Text, wird der Button deshalb
            // deaktiviert und die Leertaste läuft normal ins Textfeld – exakt
            // dieselbe Bedingung wie im bereits korrigierten Medien-Tab
            // (`MediaAssetsView`).
            .disabled(
                !AudioPlaybackService.shared.isPlaying ||
                (isSearchFieldFocused.wrappedValue && !searchText.isEmpty)
            )
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        )
        // NEU (Mehrfachauswahl): ⌘A markiert alles, was gerade sichtbar ist.
        //
        // ⚠️ WARUM NÖTIG: Ohne das ist „alle durchbenennen" bei 80 Tracks
        // nicht praktikabel – ⇧ markiert nur einen Bereich ab dem zuletzt
        // angeklickten Eintrag. Gleiches Muster wie der Leertaste-Knopf oben
        // (unsichtbarer `Button` mit `keyboardShortcut`).
        //
        // `.disabled(...)`, solange das Suchfeld fokussiert ist: Dort muss ⌘A
        // den TEXT markieren, nicht die Liste.
        .background(
            Button("Alle auswählen") {
                selectedSoundIDs = OrderedSelection(filteredFiles.map(\.id))
            }
            .keyboardShortcut("a", modifiers: .command)
            .disabled(isSearchFieldFocused.wrappedValue)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        )
        // NEU (⌘⌫, 2026-10-02): Diesen Bereich beim Verteiler anmelden –
        // siehe `syncDeleteTarget()`. Das Abmelden trägt die eigene Kennung,
        // damit der Wechsel zwischen Musik und Soundeffekten die jeweils
        // andere Anmeldung nicht mitreißt.
        .onAppear { syncDeleteTarget() }
        .onChange(of: selectedSoundIDs) { _, _ in syncDeleteTarget() }
        .onDisappear {
            deleteController.remove(.soundLibrary, id: deleteRegistrationID)
        }
    }

    // MARK: - Löschen
    /// NEU (⌘⌫, 2026-10-02): Meldet dem Verteiler, wie viele Tracks markiert
    /// sind und wie sie zu löschen wären. `withConfirmation` entscheidet nur
    /// über die Rückfrage – ⌘⌫ fragt nach, ⇧⌘⌫ löscht sofort.
    /// Der Umbenennen-Zustand EINER Zeile als Bindung.
    ///
    /// ⚠️ AUSGELAGERT (2026-10-02): Inline im `SoundFileRowView(...)`-Aufruf hat
    /// diese Bindung den Typprüfer überfordert („unable to type-check this
    /// expression in reasonable time") – dieselbe Klasse von Problem wie bei den
    /// großen Ausdrücken in `ProjectDetailView`. Als eigene Funktion ist der
    /// Aufruf wieder klein genug.
    private func renamingBinding(for file: SoundFile) -> Binding<Bool> {
        Binding(
            get: { renamingSoundID == file.id },
            set: { newValue in renamingSoundID = newValue ? file.id : nil }
        )
    }

    private func syncDeleteTarget() {
        deleteController.update(
            .soundLibrary,
            id: deleteRegistrationID,
            count: selectedSoundIDs.count,
            // NEU (Wunsch 2026-10-02): Die Eingabetaste benennt die markierte
            // Zeile direkt um.
            rename: { renamingSoundID = selectedSoundIDs.first }
        ) { withConfirmation in
            guard !selectedSoundIDs.isEmpty else { return }
            if withConfirmation {
                showingDeleteConfirm = true
            } else {
                deleteSelectedSounds()
            }
        }
    }

    /// Text der Rückfrage: bei Mehrfachauswahl mit Anzahl statt eines
    /// einzelnen Titels – sonst stünde dort nur eine der betroffenen Dateien.
    private var deleteConfirmationMessage: String {
        if selectedSoundIDs.count > 1 {
            return "\(selectedSoundIDs.count) Dateien werden in den Papierkorb gelegt."
        }
        let title = files.first { selectedSoundIDs.contains($0.id) }?.title ?? ""
        return "„\(title)" + "“ wird in den Papierkorb gelegt."
    }

    /// Die ganze Auswahl in EINEM Schritt – und damit auch mit EINER
    /// Rücknahme (siehe `MediaLibraryManager.deleteSoundFiles`).
    private func deleteSelectedSounds() {
        let ids = selectedSoundIDs.ordered
        guard !ids.isEmpty else { return }
        libraryManager.deleteSoundFiles(ids: ids, category: category)
        selectedSoundIDs.removeAll()
    }

    // MARK: - Header (Suche, Filter, Import)

    /// GEÄNDERT (Performance): Nimmt die bereits berechneten, verfügbaren
    /// Filter-Werte entgegen (siehe `body`) statt sie über die Computed
    /// Properties `availableGenres`/`availableMoods`/`availableKeys` bei
    /// jedem Zugriff erneut über die ganze Bibliothek aufzubauen.
    private func header(availableGenres: [String], availableMoods: [String], availableKeys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Suchen...", text: $searchText)
                        .textFieldStyle(.plain)
                        .focused(isSearchFieldFocused)
                        // NEU (YouTube-Suche): Enter sucht weiter – aber nur,
                        // wenn die eigene Bibliothek NICHTS hergibt. Gibt es
                        // Treffer, bleibt Enter ohne Sonderbedeutung, sonst
                        // würde man beim Tippen versehentlich den Browser
                        // öffnen.
                        .onSubmit {
                            guard filteredFiles.isEmpty else { return }
                            openExternalSearch()
                        }
                }
                .padding(6)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Spacer()

                Button {
                    importViaOpenPanel()
                } label: {
                    Label("Importieren", systemImage: "plus")
                }
            }

            HStack(spacing: 10) {
                filterMenu(title: "Genre", values: availableGenres, selection: $selectedGenres)
                filterMenu(title: "Stimmung", values: availableMoods, selection: $selectedMoods)
                filterMenu(title: "Tonart", values: availableKeys, selection: $selectedKeys)

                HStack(spacing: 4) {
                    Text("BPM").font(.appFont(size: 12)).foregroundStyle(.secondary)
                    TextField("von", text: $minBPMText)
                        .frame(width: 44)
                        .focused($focusedBPMField, equals: .min)
                        .onChange(of: minBPMText) { _, newValue in
                            let filtered = newValue.filter(\.isNumber)
                            if filtered != newValue { minBPMText = filtered }
                        }
                    Text("–").foregroundStyle(.secondary)
                    TextField("bis", text: $maxBPMText)
                        .frame(width: 44)
                        .focused($focusedBPMField, equals: .max)
                        .onChange(of: maxBPMText) { _, newValue in
                            let filtered = newValue.filter(\.isNumber)
                            if filtered != newValue { maxBPMText = filtered }
                        }
                }
                .textFieldStyle(.roundedBorder)

                // NEU (Copyright-Filter): Eigenes kleines Menü statt
                // `filterMenu(...)` – letzteres ist auf `Set<String>`-
                // Mehrfachauswahl aus dynamischen Werten zugeschnitten,
                // hier gibt es aber immer genau drei feste, bekannte
                // Optionen (siehe `CopyrightFilterOption`).
                Menu {
                    ForEach(CopyrightFilterOption.allCases) { option in
                        Button {
                            copyrightFilter = option
                        } label: {
                            if copyrightFilter == option {
                                Label(option.rawValue, systemImage: "checkmark")
                            } else {
                                Text(option.rawValue)
                            }
                        }
                    }
                } label: {
                    Label(
                        copyrightFilter == .all ? "Copyright" : copyrightFilter.rawValue,
                        systemImage: "exclamationmark.shield"
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if hasActiveFilters {
                    Button("Filter zurücksetzen") { resetFilters() }
                        .font(.appFont(size: 12))
                }

                Spacer()

                // NEU (Sortierung, 2026-09-29): Menü ganz rechts in der
                // Filterzeile – gleiche Bauart und gleiches Symbol wie im
                // Medien-Tab (siehe `MediaAssetsView.header`): das Symbol
                // bleibt immer gleich, der Text zeigt die aktuelle
                // Reihenfolge, und der Haken markiert den Eintrag.
                Menu {
                    ForEach(SoundSortOrder.allCases) { order in
                        Button {
                            soundSortOrder = order
                        } label: {
                            if order == soundSortOrder {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                } label: {
                    Label(soundSortOrder.title, systemImage: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private func filterMenu(title: String, values: [String], selection: Binding<Set<String>>) -> some View {
        Menu {
            if values.isEmpty {
                Text("Keine Werte vorhanden").foregroundStyle(.secondary)
            } else {
                ForEach(values, id: \.self) { value in
                    Toggle(value, isOn: Binding(
                        get: { selection.wrappedValue.contains(value) },
                        set: { isOn in
                            if isOn { selection.wrappedValue.insert(value) }
                            else { selection.wrappedValue.remove(value) }
                        }
                    ))
                }
            }
        } label: {
            Label(
                selection.wrappedValue.isEmpty ? title : "\(title) (\(selection.wrappedValue.count))",
                systemImage: "line.3.horizontal.decrease.circle"
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func emptyState(hasFiles: Bool) -> some View {
        VStack(spacing: 8) {
            Image(systemName: category == .music ? "music.note" : "waveform")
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

    // MARK: - Filter-Logik

    private var hasActiveFilters: Bool {
        !selectedGenres.isEmpty || !selectedMoods.isEmpty || !selectedKeys.isEmpty
            || minBPM != nil || maxBPM != nil || !searchText.isEmpty || copyrightFilter != .all
    }

    private func resetFilters() {
        searchText = ""
        selectedGenres = []
        selectedMoods = []
        selectedKeys = []
        minBPMText = ""
        maxBPMText = ""
        copyrightFilter = .all
    }

    private func matchesSearch(_ file: SoundFile) -> Bool {
        guard !searchText.isEmpty else { return true }
        // GEÄNDERT (Titel/Artist-Trennung): `artist` ist inhaltlich Teil
        // dessen, wonach man nach einem Track sucht (z.B. "Alle Tracks von
        // X"), daher hier mit in die Haystacks aufgenommen – analog zu
        // `key` über `compactMap { $0 }`, da `artist` ebenfalls optional
        // ist.
        let haystacks = [file.title] + file.genres + file.moods + [file.key, file.artist].compactMap { $0 }
        return haystacks.contains { $0.localizedCaseInsensitiveContains(searchText) }
    }

    /// GEÄNDERT (Mehrfach-Genres/-Stimmungen): vergleicht die Auswahl jetzt
    /// gegen mehrere Werte (`genres`/`moods`) – trifft zu, wenn keine
    /// Auswahl aktiv ist, oder sich Auswahl und Item-Werte überschneiden.
    private func matchesFilterSet(_ selection: Set<String>, values: [String]) -> Bool {
        guard !selection.isEmpty else { return true }
        return !selection.isDisjoint(with: values)
    }

    private func matchesFilterSet(_ selection: Set<String>, value: String?) -> Bool {
        guard !selection.isEmpty else { return true }
        guard let value else { return false }
        return selection.contains(value)
    }

    private func matchesBPMRange(_ bpm: Int?) -> Bool {
        guard minBPM != nil || maxBPM != nil else { return true }
        guard let bpm else { return false }
        if let minBPM, bpm < minBPM { return false }
        if let maxBPM, bpm > maxBPM { return false }
        return true
    }

    /// NEU (Copyright-Filter): siehe `CopyrightFilterOption` oben – bei
    /// `.all` trifft jeder Track zu, sonst muss `isCopyrighted` exakt zum
    /// gewählten Zustand passen.
    private func matchesCopyrightFilter(_ isCopyrighted: Bool) -> Bool {
        switch copyrightFilter {
        case .all: return true
        case .copyrightedOnly: return isCopyrighted
        case .notCopyrightedOnly: return !isCopyrighted
        }
    }

    private func distinctSortedValues(_ values: [String]) -> [String] {
        Array(Set(values.filter { !$0.isEmpty })).sorted()
    }

    // MARK: - Import ("+"-Button)

    private func importViaOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        panel.message = category == .music
            ? "Musik-Dateien importieren"
            : "Soundeffekt-Dateien importieren"

        guard panel.runModal() == .OK else { return }
        performImport(sourceURLs: panel.urls)
    }

    // MARK: - Import (Drag & Drop)

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }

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

    // GEÄNDERT (Performance-Überarbeitung): `importSoundFiles` ist jetzt
    // `async` (siehe MediaLibraryManager) – der Aufruf hier läuft daher in
    // einem eigenen `Task`, damit `performImport` selbst weiterhin
    // synchron aus dem Button-/Drop-Handler heraus aufgerufen werden kann.
    private func performImport(sourceURLs: [URL]) {
        Task {
            let duplicateCount = await libraryManager.importSoundFiles(sourceURLs: sourceURLs, category: category)
            // NEU (Einstellungen-Ausbau): siehe `LibrarySettings.showImportSummary`.
            // Übersprungene Dateien werden immer gemeldet – das ist keine
            // Statistik, sondern die Erklärung dafür, warum eine gerade
            // hereingezogene Datei nicht erscheint.
            guard AppSettingsStore.shared.data.library.showImportSummary else { return }
            if duplicateCount > 0 {
                duplicateAlertMessage = duplicateCount == 1
                    ? "1 Datei war bereits in der Bibliothek und wurde übersprungen."
                    : "\(duplicateCount) Dateien waren bereits in der Bibliothek und wurden übersprungen."
                showingDuplicateAlert = true
            }
        }
    }
}
