import SwiftUI
import AppKit

/// NEU (Bibliothek-Feature, Phase 11): Eine einzelne Zeile in der Musik-/
/// Soundeffekt-Liste (`SoundLibraryView`). Zeigt Play/Pause-Button,
/// Waveform mit Playhead, Titel + Metadaten-Badges sowie die Dauer, und
/// bietet per Kontextmenü Bearbeiten/Löschen an.
///
/// Bewusst KEIN `@Environment(AudioPlaybackService.self)` – der Player ist
/// (wie `FileSystemService.shared`) ein reiner Singleton ohne eigene
/// Environment-Injection (siehe `AudioPlaybackService.swift`). Da er
/// `@Observable` ist, genügt der direkte Zugriff auf `.shared`: SwiftUI
/// verfolgt jeden Property-Zugriff innerhalb von `body` automatisch, auch
/// ohne `@Environment`/`@Bindable`.
struct SoundFileRowView: View {
    @Environment(MediaLibraryManager.self) private var libraryManager

    let file: SoundFile
    let category: SoundFileCategory
    // NEU (Bugfix, Type-to-Search): Meldet der übergeordneten
    // `SoundLibraryView` zurück, ob GERADE irgendein Bearbeiten-Sheet aus
    // dieser Liste offen ist – Grundlage für den `isSuppressed`-Schalter
    // von `TypeToFocusSearchModifier` (siehe dort). Bewusst ein simples
    // `Bool`-Binding statt z.B. der `file.id` – die Liste braucht nur die
    // Ja/Nein-Information "gerade tippen im Sheet blockieren", nicht,
    // WELCHE Zeile es ist.
    @Binding var isEditorSheetPresented: Bool
    /// NEU (Inline-Umbenennen), GEÄNDERT (Wunsch 2026-10-02): Liegt NICHT mehr
    /// als eigener Zustand IN der Zeile, sondern beim ELTERNTEIL
    /// (`SoundLibraryView`). Nur so kann die Eingabetaste von außen den
    /// Umbenennen-Modus starten (siehe `KeyboardActionController`).
    @Binding var isRenamingTitle: Bool

    /// NEU (Mehrfachauswahl, 2026-09-30): Ist DIESE Zeile markiert?
    /// Vorher gab es in dieser Liste überhaupt keine Auswahl – nur den
    /// Abspiel-Knopf und das Kontextmenü.
    var isSelected: Bool = false
    /// Wird bei einem einfachen Klick auf die Zeile gerufen – der Aufrufer
    /// führt die Auswahl (siehe `SoundLibraryView.selectSound`).
    var onSelect: () -> Void = {}
    /// Anzahl der markierten Zeilen und die gemeinsame Umbenennung. Der
    /// Menüeintrag erscheint nur an einer markierten Zeile, sonst böte das
    /// Menü einer unmarkierten Zeile die Umbenennung fremder Dateien an.
    var multiSelectionCount: Int = 0
    var onMultiRename: (() -> Void)? = nil
    /// NEU (Mehrfachauswahl): gemeinsames Bearbeiten (Gemischt-Prinzip –
    /// gleiche Werte werden gezeigt, unterschiedliche bleiben leer und
    /// werden erst durch Tippen vereinheitlicht).
    var onMultiEdit: (() -> Void)? = nil

    @State private var showingEditor = false
    /// NEU (Zuschneiden, 2026-10-02): Blatt mit dem Zuschnitt-Editor.
    @State private var showingTrimEditor = false
    @State private var showingDeleteAlert = false
    // NEU (Design-Überarbeitung): Steuert die Hover-Animationen dieser
    // Zeile (dezenter Hintergrund, leichtes "Anheben" der Zeile, Play-
    // Button-Scale). Bewusst lokaler `@State` statt eines globalen
    // Hover-Trackings, da `.onHover` in SwiftUI ohnehin pro View isoliert
    // feuert – jede Zeile kennt nur ihren eigenen Hover-Zustand.
    @State private var isHovered = false

    // NEU (Design-Überarbeitung): Deckkraft des Glanz-Overlays unten –
    // dasselbe Prinzip wie bei `AssetItemView`/`PremiereProLogoButton`
    // (ProjectDetailView), hier übernommen, damit die Bibliothek-Zeilen
    // optisch zum Rest der App passen.
    private var glanzOpacity: Double {
        isHovered ? 0.16 : 0
    }

    private var playback: AudioPlaybackService { AudioPlaybackService.shared }

    private var isCurrentlyLoaded: Bool {
        playback.currentlyPlayingID == file.id
    }

    private var isCurrentlyPlaying: Bool {
        isCurrentlyLoaded && playback.isPlaying
    }

    /// Fortschritt als Bruchteil `[0...1]` für `WaveformView` – nur
    /// relevant, solange GENAU dieser Track geladen ist. `duration` kann
    /// theoretisch `nil` oder `0` sein (Waveform-Berechnung noch nicht
    /// abgeschlossen), daher der Guard gegen Division durch 0.
    ///
    /// HINWEIS (Performance): Diese Property wird bewusst NIRGENDS mehr in
    /// `body` gelesen – die Berechnung lebt jetzt in
    /// `SoundfileWaveformContainer` (siehe unten), weil sie sonst 20x pro
    /// Sekunde den kompletten Zeilen-Body neu auswerten würde.
    var body: some View {
        HStack(spacing: 12) {
            Button {
                playback.togglePlayPause(soundFile: file, category: category)
            } label: {
                Image(systemName: isCurrentlyPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 20)
                    // NEU (Design-Überarbeitung): Play-Button reagiert beim
                    // Hover leicht "elastisch" – kleiner Skalierungs-Sprung
                    // statt eines reinen Farbwechsels, damit die Zeile auch
                    // ohne Maus-Klick spürbar interaktiv wirkt.
                    .scaleEffect(isHovered ? 1.12 : 1.0)
                    .foregroundStyle(isHovered || isCurrentlyPlaying ? Color.accentColor : .primary)
            }
            .buttonStyle(.plain)
            // BUGFIX: Verhindert, dass ein Klick auf den Play-Button den
            // Tastatur-Fokus übernimmt – siehe ausführlicher Kommentar in
            // `SoundLibraryView` (`.focusable(false)` auf der `List`).
            // Doppelte Absicherung direkt am Button, falls die Liste in
            // einer künftigen SwiftUI-Version trotz `.focusable(false)`
            // wieder Fokus an einzelne Steuerelemente in ihren Zeilen
            // durchreichen sollte.
            .focusable(false)
            .help(isCurrentlyPlaying ? "Pausieren" : "Abspielen")
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isHovered)

            // NEU (Performance, "Ruckeln bei laufender Wiedergabe"):
            // Die Waveform liegt in einer eigenen Zwischen-View
            // (`SoundfileWaveformContainer`), die als EINZIGE
            // `AudioPlaybackService.currentTime` liest – siehe dortige
            // Doku. Vorher wurde der Fortschritt direkt hier im `body`
            // berechnet; dadurch hat diese Zeile 20x pro Sekunde
            // KOMPLETT neu gerendert (Play-Button, Titel, Artist, Badges,
            // Glanz-Overlay, Zeilen-Schatten, Hover-Skalierung …).
            SoundfileWaveformContainer(
                playback: playback,
                file: file,
                category: category,
                isCurrentlyLoaded: isCurrentlyLoaded,
                isCurrentlyPlaying: isCurrentlyPlaying,
                onSelect: onSelect
            )
            .frame(height: 36)
            // NEU: Waveform-Peaks werden nur einmalig beim Import
            // berechnet (siehe WaveformGenerator/MediaLibraryManager).
            // Fehlt der Cache trotzdem noch (z.B. weil die Berechnung
            // beim Import fehlgeschlagen ist), wird er beim ersten
            // Anzeigen dieser Zeile einmalig nachgeholt.
            .onAppear {
                libraryManager.regenerateWaveformIfNeeded(for: file)
            }

            // GEÄNDERT (Titel/Artist-Trennung): war vorher nur eine
            // Titel-Zeile + Badges. Jetzt optional eine zweite, kleinere
            // Zeile für den Artist dazwischen (Titel > Artist > Badges,
            // in absteigender visueller Gewichtung) – exakt wie bei
            // gängigen Musik-Apps (Titel fett/groß, Interpret klein und
            // gedämpft direkt darunter). Fehlt der Artist (Normalfall bei
            // frisch importierten Tracks), entfällt die Zeile komplett
            // statt eine leere Lücke zu lassen.
            VStack(alignment: .leading, spacing: 2) {
                // GEÄNDERT (YouTube-Copyright-Badge): Titel steht jetzt in
                // einer eigenen `HStack`, damit das Copyright-Icon direkt
                // danach in derselben Zeile Platz findet, statt eine
                // eigene Zeile zu beanspruchen. Nutzt das bereits im
                // Projekt vorhandene "Copyright"-Bild-Asset (kein
                // SF Symbol, siehe Feature-Plan).
                HStack(spacing: 4) {
                    // GEÄNDERT (Inline-Umbenennen): Der Titel wird an Ort und
                    // Stelle bearbeitbar – Schrift und Zeilenbegrenzung sind
                    // exakt die des Anzeigetexts, damit die Zeile beim
                    // Umschalten nicht springt. Umbenannt wird nur der TITEL
                    // im Modell; die Datei auf der Festplatte heißt
                    // weiterhin `file.fileName` (so wie schon bisher beim
                    // Umbenennen über den Metadaten-Editor).
                    InlineRenameText(
                        text: file.title,
                        font: .appFont(size: 13),
                        isEditing: $isRenamingTitle,
                        onCommit: { newTitle in
                            libraryManager.renameSoundFile(id: file.id, category: category, newTitle: newTitle)
                        }
                    )

                    if file.isCopyrighted {
                        Image("Copyright")
                            .smoothlyScaled()
                            .resizable()
                            .scaledToFit()
                            .frame(width: 13, height: 13)
                            .help("Enthält urheberrechtlich geschütztes Material – YouTube Copyright Claim möglich")
                    }
                }

                if let artist = file.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.appFont(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if hasAnyBadge {
                    HStack(spacing: 6) {
                        // GEÄNDERT (Mehrfach-Genres/-Stimmungen): pro
                        // Eintrag in `genres`/`moods` ein eigenes Badge,
                        // statt wie bisher höchstens eines pro Kategorie.
                        // GEÄNDERT (Design-Überarbeitung, Badge-Farben):
                        // jede Metadaten-Kategorie bekommt jetzt eine
                        // eigene Farbcodierung statt der bisherigen
                        // einheitlichen `.secondary`-Farbe – siehe
                        // `LibraryBadgeStyling`.
                        ForEach(file.genres, id: \.self) { genre in
                            if !genre.isEmpty { metaBadge(genre, color: LibraryBadgeStyling.genreColor) }
                        }
                        ForEach(file.moods, id: \.self) { mood in
                            if !mood.isEmpty { metaBadge(mood, color: LibraryBadgeStyling.moodColor) }
                        }
                        if let key = file.key, !key.isEmpty {
                            metaBadge(key, color: LibraryBadgeStyling.keyColor(for: key))
                        }
                        if let bpm = file.bpm {
                            metaBadge("\(bpm) BPM", color: LibraryBadgeStyling.bpmColor(for: bpm))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // NEU (Bugfix 2026-09-30): Diese Spalte ohne eigene Geste
            // beansprucht den Mausdruck – sonst fällt er an AppKit durch und
            // der Drag-Beobachter sieht die Bewegung nie. Genaue Begründung
            // und die Messung: siehe `claimsMousePressForFileDrag`.
            //
            // GEÄNDERT (Auswahl in der Bibliothek): Dabei meldet sie jetzt
            // den Klick für die Auswahl. Das MUSS hier passieren und kann
            // nicht an der Zeile hängen: Diese Geste gewinnt gegen jede
            // Geste der übergeordneten View, ein Tap-Handler der Zeile würde
            // also nie gerufen.
            .claimsMousePressForFileDrag(onClick: onSelect)

            Text(formattedDuration)
                .font(.appFont(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                // NEU (Bugfix 2026-09-30): aus demselben Grund auch hier –
                // die Dauer ist ein reiner Text ohne eigene Geste.
                // GEÄNDERT (Auswahl): meldet den Klick wie die Titelspalte.
                .claimsMousePressForFileDrag(onClick: onSelect)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        // NEU (Bugfix 2026-09-29, ZWEITER Anlauf: „der Drag startet nur von
        // der Waveform aus, vom Namen der Datei passiert nichts").
        //
        // DER ERSTE VERSUCH WAR FALSCH: Ich hatte die Textauswahl des Titels
        // in Verdacht. `.textSelection(.disabled)` allein hat am Verhalten
        // aber NICHTS geändert – die Textauswahl war es also nicht.
        //
        // DIE ECHTE URSACHE ist, WER den Mausdruck bekommt:
        // Den Beginn eines Zugs erkennt ein programmweiter Ereignis-
        // Beobachter (`FileDragController`, siehe
        // `Services/FileDragArea.swift` – nötig, weil eine AppKit-Fläche,
        // die die Maus selbst annimmt, in dieser Zeile den Abspiel-Knopf
        // und das Kontextmenü verschlucken würde). So ein Beobachter sieht
        // ein Ereignis nur, solange es den NORMALEN Weg durch die Ereignis-
        // Verteilung nimmt.
        //
        // Beansprucht SwiftUI den Druck NICHT, fällt er an die AppKit-
        // Ansichten darunter durch – hier an die Zeilenverfolgung der
        // `List` (ein `NSTableView`). Die beginnt beim Drücken eine EIGENE,
        // innere Ereignisschleife und holt sich die Maus-Zieh-Ereignisse
        // direkt aus der Warteschlange, an der Verteilung vorbei. Der
        // Beobachter bekommt dann den Druck noch mit, das Ziehen aber nie –
        // und es passiert: nichts.
        //
        // WARUM DIE WAVEFORM FUNKTIONIERTE: Sie beansprucht den Druck
        // selbst – sie hat eine Klick-Geste zum Springen (`WaveformView`,
        // `.onTapGesture`). Damit kommt die AppKit-Zeilenverfolgung gar
        // nicht erst zum Zug und die Ereignisse fließen normal.
        //
        // Und deshalb funktioniert es bei den Medien-KACHELN seit jeher
        // überall: Die ganze Kachel trägt eine Tap-Geste (`handleClick()`).
        // Der Fehler konnte nur die Musik-/Soundeffekt-Zeile treffen, weil
        // dort nur ein Teil der Zeile eine Geste hatte.
        //
        // DIE BEHEBUNG ist damit genau derselbe Zustand wie bei Waveform
        // und Kachel: Eine (absichtlich folgenlose) Tap-Geste über die
        // GANZE Zeile. Sie beansprucht den Druck, tut aber nichts – weder
        // Auswahl noch Ton. Ein Klick auf die Zeile verhielt sich vorher
        // schon folgenlos, hier ändert sich also nichts sichtbar.
        //
        // ⚠️ GEÄNDERT 2026-09-30 (dritter Anlauf): Hier stand
        // zwischenzeitlich `.onTapGesture { }` auf der GANZEN Zeile. Das war
        // zu VIEL: Die Geste hat sich mit der Klick-Geste der Waveform
        // gestritten, und dann lief der Drag an der Titelspalte, aber nicht
        // mehr über der Waveform – genau andersherum als vorher.
        //
        // Die Beanspruchung sitzt deshalb jetzt in den beiden Teilbereichen
        // OHNE eigene Geste: an der Titelspalte und an der Dauer-Anzeige
        // (siehe `.claimsMousePressForFileDrag()` unten). Waveform (eigene
        // Klick-Geste zum Springen) und Abspiel-Knopf bleiben unangetastet.
        //
        // DIE MESSUNG dazu (Diagnose-Protokoll der App, drei Züge in
        // derselben Musik-Zeile):
        //   Druck bei x=39 und x=56 im Zeileninneren (Waveform) → KEIN Drag
        //   Druck bei x=529 (Titelspalte)                         → Drag läuft
        // In der Runde davor (ohne Geste auf der Zeile) war es genau
        // umgekehrt: Waveform ja, Titel nein.
        //
        // Zusätzlich bleibend: In einer ziehbaren Zeile soll ein Druck mit
        // anschließender Bewegung nicht den Titel markieren – eine
        // Bibliotheks-Zeile ist keine Textseite.
        .textSelection(.disabled)
        // NEU (Design-Überarbeitung): Dezenter Hover-Zustand für die
        // gesamte Zeile – leicht getönter Hintergrund + minimales
        // "Anheben" per Scale, orientiert an macOS-Listen-Interaktionen
        // (z.B. Finder/Music.app). Übergang siehe `.animation(...)` unten.
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(
                    // NEU (Mehrfachauswahl): Die markierte Zeile bekommt die
                    // Akzentfärbung – wie die Kacheln im Medien-Tab. Beim
                    // Überfahren leicht kräftiger, damit klar bleibt, dass
                    // die Maus gerade hier ist.
                    isSelected
                        ? Color.accentColor.opacity(isHovered ? 0.24 : 0.18)
                        : Color.secondary.opacity(isHovered ? 0.1 : 0)
                )
        )
        // NEU (Design-Überarbeitung): Glanz-Overlay – simuliert eine
        // Lichtquelle von oben links, nur beim Hover sichtbar (siehe
        // `AssetItemView` in ProjectDetailView, exakt gleiches Muster).
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(glanzOpacity),
                            Color.white.opacity(0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottom
                    )
                )
                .allowsHitTesting(false)
        )
        .scaleEffect(isHovered ? 1.006 : 1.0)
        // GEÄNDERT (Design-Überarbeitung): Sanfterer, etwas längerer
        // Übergang (`easeInOut` statt `easeOut`, 0.22s statt 0.15s) –
        // vorher "poppte" die Hover-Fläche beim Reinfahren zu abrupt auf.
        .animation(.easeInOut(duration: 0.22), value: isHovered)
        // GEÄNDERT (Bugfix): `.onHover` durch `.scrollSafeHover` ersetzt –
        // siehe `HoverTrackingModifier.swift`. Verhindert, dass eine Zeile
        // beim Scrollen unter einem unbewegten Cursor optisch im
        // Hover-Zustand "hängen bleibt".
        .scrollSafeHover { hovering in
            isHovered = hovering
        }
        // GEÄNDERT (2. Bugfix „Premiere Pro nimmt Musik/Soundeffekte nicht
        // an"): Der Drag läuft jetzt über eine echte macOS-Drag-Session mit
        // der Datei-URL als Pasteboard-Inhalt. Vorher stand hier
        // `.onDrag { dragItemProvider() }` – SwiftUI arbeitet dabei mit
        // einem `NSItemProvider`, und der ist ein VERSPRECHEN: Er meldet die
        // Typen nur an und liefert den Inhalt erst auf Nachfrage. Der Finder
        // versteht das, Premiere Pro nicht – es sieht beim Überfahren keinen
        // Inhalt zu `public.file-url` und lehnt den Drop ab. Nachgemessen in
        // `/tmp/windowprobe/dragpayload2.swift`.
        //
        // Die Fläche liegt als `.background` und nimmt SELBST KEINE
        // Maus-Ereignisse an (`hitTest` → `nil`): Abspiel-Knopf,
        // Kontextmenü und der in der Zeile bearbeitbare Titel bleiben
        // deshalb unverändert benutzbar. Gestartet wird die Session von
        // einem Beobachter, der die Ereignisse nur ANSIEHT – die ganze
        // Begründung steht in `Services/FileDragArea.swift`.
        .background(
            FileDragAnchor(fileURL: draggedFileURL)
                // NEU (Bugfix 2026-09-30): eigene Identität pro Zeile – siehe
                // die ausführliche Begründung in `MediaFileTileView`. Eine
                // AppKit-View aus einer `NSViewRepresentable` darf von SwiftUI
                // zwischen Listenelementen wiederverwendet werden; die darin
                // gehaltene Datei-URL könnte dann zu einer anderen Zeile
                // gehören, als die, die man anfasst.
                .id(file.id)
        )
        // NEU (Auswahl in der Bibliothek): Ein Klick auf den Rest der Zeile
        // (Abstände, Bereich neben den Badges) meldet die Auswahl ebenfalls.
        // Die Flächen, die den Druck beanspruchen (Titelspalte, Dauer,
        // Wellenform), haben ihre eigene Meldung – siehe die Erklärung dort.
        .onTapGesture { onSelect() }
        .contextMenu {
            // NEU (Inline-Umbenennen): Statt eines Extra-Fensters wird der
            // Titel direkt in der Zeile bearbeitbar.
            Button("Umbenennen...") { isRenamingTitle = true }
            Button("Bearbeiten...") { showingEditor = true }
            // NEU (Zuschneiden, 2026-10-02): Öffnet den Zuschnitt-Editor
            // (siehe `AudioTrimEditorView`) – vorne, hinten und mitten drin
            // schneiden, mit Vorschlag für Stille an den Rändern, Fades und
            // Hörprobe.
            Button("Zuschneiden...") { showingTrimEditor = true }
            // NEU (Mehrfachauswahl): gemeinsame Aktion für alle markierten
            // Dateien – die Nummern folgen der Reihenfolge des Markierens.
            if multiSelectionCount > 1, isSelected, let onMultiRename {
                Divider()
                Button("\(multiSelectionCount) Dateien umbenennen …") { onMultiRename() }
                if let onMultiEdit {
                    Button("\(multiSelectionCount) Dateien bearbeiten …") { onMultiEdit() }
                }
            }
            Divider()
            // NEU ("Im Finder anzeigen"-Feature)
            Button("Im Finder anzeigen") { revealInFinder() }
            Divider()
            Button("Löschen", role: .destructive) { showingDeleteAlert = true }
        }
        .sheet(isPresented: $showingEditor) {
            SoundFileMetadataEditorView(file: file, category: category)
        }
        // NEU (Bugfix, Type-to-Search): Sheet öffnet/schließt sich ->
        // Parent-Liste informieren, siehe `isEditorSheetPresented` oben.
        // GEÄNDERT (Inline-Umbenennen): Das Flag unterdrückt Type-to-Search –
        // das gilt jetzt auch, solange ein Name direkt in der Zeile bearbeitet
        // wird. Sonst würde jedes getippte Zeichen stattdessen die
        // Bibliothek-Suche füllen.
        .onChange(of: showingEditor) { _, _ in syncTypingSuppression() }
        .onChange(of: isRenamingTitle) { _, _ in syncTypingSuppression() }
        .alert("Track wirklich löschen?", isPresented: $showingDeleteAlert) {
            Button("Abbrechen", role: .cancel) {}
            Button("Löschen", role: .destructive) {
                libraryManager.deleteSoundFile(id: file.id, category: category)
            }
        } message: {
            Text("„\(file.title)" + "“ wird in den Papierkorb gelegt (endgültig gelöscht wird erst ab 10 GB).")
        }
        // NEU (Zuschneiden): Der Editor als eigenes Blatt.
        .sheet(isPresented: $showingTrimEditor) {
            AudioTrimEditorView(file: file, category: category)
        }
        .onChange(of: showingTrimEditor) { _, isOpen in
            // Die Tippsuche der Liste muss pausieren, solange das Blatt offen
            // ist – sonst springt sie beim Tippen an. Beim Schließen nur dann
            // freigeben, wenn nicht ohnehin noch ein anderes Blatt offen ist.
            if isOpen {
                isEditorSheetPresented = true
            } else if !showingEditor {
                isEditorSheetPresented = false
            }
        }
    }

    /// GEÄNDERT (2. Bugfix „Premiere Pro nimmt Musik/Soundeffekte nicht
    /// an"): Liefert nur noch die Datei-URL. Den Drag-Inhalt selbst baut
    /// nicht mehr diese Zeile, sondern `FileDragAnchorView.startDragSession`
    /// (siehe `Services/FileDragArea.swift` – dort steht die Messung, die
    /// belegt, warum ein `NSItemProvider` nicht genügt).
    ///
    /// Der Security-Scope des Media Ordners wird bewusst NICHT geöffnet: Es
    /// wird keine Datei gelesen, sondern nur ihr PFAD weitergegeben – die
    /// entgegennehmende App öffnet die Datei später selbst über diesen Pfad,
    /// unser Sandbox-Zugriff ist dafür ohne Belang.
    private func draggedFileURL() -> URL? {
        // Ohne bekannten Media Ordner lässt sich der Pfad gar nicht bilden –
        // `FileSystemService.soundFileURL` liefert dann einen
        // Platzhalterpfad, der als Drag-Inhalt nur Verwirrung stiftet.
        guard BookmarkService.shared.mediaFolderURL != nil else { return nil }

        return FileSystemService.shared.soundFileURL(fileName: file.fileName, category: category)
    }

    /// NEU ("Im Finder anzeigen"-Feature): Analog zu `draggedFileURL()` –
    /// kurzzeitig den Security-Scope des (außerhalb der Sandbox liegenden)
    /// Media Ordners öffnen, bevor Finder den Pfad auflöst.
    private func revealInFinder() {
        guard let mediaFolderURL = BookmarkService.shared.mediaFolderURL else { return }
        let access = mediaFolderURL.startAccessingSecurityScopedResource()
        defer { if access { mediaFolderURL.stopAccessingSecurityScopedResource() } }

        let fileURL = FileSystemService.shared.soundFileURL(fileName: file.fileName, category: category)
        FileSystemService.shared.revealInFinder(urls: [fileURL])
    }

    /// NEU (Inline-Umbenennen): Fasst die beiden Gründe zusammen, aus denen
    /// die übergeordnete Liste gerade KEINE Tastatureingaben abfangen darf –
    /// siehe die beiden `onChange`-Einhängepunkte weiter oben.
    private func syncTypingSuppression() {
        isEditorSheetPresented = showingEditor || isRenamingTitle
    }

    private var hasAnyBadge: Bool {
        !file.genres.isEmpty || !file.moods.isEmpty
            || (file.key?.isEmpty == false) || file.bpm != nil
    }

    private var formattedDuration: String {
        guard let duration = file.duration, duration.isFinite, duration >= 0 else { return "--:--" }
        let totalSeconds = Int(duration.rounded())
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    /// GEÄNDERT (Design-Überarbeitung, Badge-Farben): nimmt jetzt eine
    /// `color` entgegen statt fest `.secondary` zu verwenden – Text UND
    /// (transparenter) Hintergrund richten sich nach dieser Farbe, damit
    /// Genre/Stimmung/Tonart/BPM auf einen Blick unterscheidbar sind
    /// (siehe `LibraryBadgeStyling` für die konkrete Farbzuordnung).
    /// Default bleibt `.secondary`, falls das Badge mal ohne explizite
    /// Farbe genutzt wird.
    @ViewBuilder
    private func metaBadge(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(.appFont(size: 10))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .clipShape(Capsule())
    }
}

// MARK: - Isolierter Playhead

/// NEU (Performance, "Playhead ruckelt / Liste hängt"): Diese winzige
/// Zwischen-View ist der EINZIGE Ort in der Bibliothek, der
/// `AudioPlaybackService.currentTime` liest.
///
/// Warum überhaupt: Der Wert ändert sich 20x pro Sekunde (0.05s-Timer,
/// siehe `AudioPlaybackService.startProgressTimer`). Vorher wurde er direkt
/// im `body` von `SoundFileRowView` gelesen, um `progress` zu berechnen –
/// und ein gelesener beobachteter Wert bedeutet: SwiftUI wertet den
/// KOMPLETTEN Body dieser View neu aus, sobald er sich ändert. Also 20x pro
/// Sekunde: Play-Button mit eigener Hover-Animation, Titel, Artist,
/// Metadaten-Badges, Glanz-Gradient, `.scaleEffect` der Zeile, die
/// Schatten der Zeile und der `Canvas` der Waveform samt Neuzeichnung aller
/// Balken. Das war der spürbare Ruckler bei laufender Wiedergabe.
///
/// Jetzt rendert nur noch diese View neu. Alle Parameter, die sich NICHT
/// 20x/Sekunde ändern (Track, Dauer, „ist geladen", „spielt gerade"),
/// kommen fertig berechnet herein – die Zeile selbst liest nur noch
/// `currentlyPlayingID`/`isPlaying`, die sich ausschließlich bei
/// Play/Pause ändern.
private struct SoundfileWaveformContainer: View {
    let playback: AudioPlaybackService
    let file: SoundFile
    let category: SoundFileCategory
    /// Ob GENAU dieser Track geladen ist (günstig: ändert sich nur beim
    /// Trackwechsel).
    let isCurrentlyLoaded: Bool
    /// Ob er gerade tatsächlich läuft (steuert nur den Glow).
    let isCurrentlyPlaying: Bool

    /// NEU (Auswahl über die Wellenform): Ein Klick auf die Wellenform meldet
    /// die Zeile nach oben – dieselbe Auswahl wie beim Klick auf den Titel.
    let onSelect: () -> Void

    /// Fortschritt als Bruchteil `[0...1]`. `duration` kann `nil` oder `0`
    /// sein (Waveform-Berechnung noch offen) – daher der Guard gegen
    /// Division durch 0.
    private var progress: Double {
        guard isCurrentlyLoaded, let duration = file.duration, duration > 0 else { return 0 }
        return min(max(0, playback.currentTime / duration), 1)
    }

    var body: some View {
        // NEU (Einstellungen-Ausbau): Die Wellenform lässt sich abschalten
        // (siehe `LibrarySettings.showWaveforms`). Statt eines leeren
        // Platzes bleibt dann eine schlichte Fortschrittslinie stehen –
        // sonst würde der Zeilenaufbau springen, sobald man die Einstellung
        // umstellt.
        Group {
            if AppSettingsStore.shared.data.library.showWaveforms {
                WaveformView(
                    peaks: file.waveformPeaks ?? [],
                    progress: progress,
                    onSeek: { fraction in
                        // NEU (Auswahl über die Wellenform, 2026-10-02): Ein
                        // Klick auf die Wellenform wählt die Zeile aus – mit
                        // ⌘/⇧ wie überall (siehe `SoundLibraryView`).
                        onSelect()

                        // ⚠️ MIT TASTENMODIFIZIERER WIRD NICHT ABGESPIELT: Wer
                        // gerade ⌘ oder ⇧ hält, stellt eine Auswahl zusammen
                        // – da wäre ein Ton bei jedem Klick nur im Weg.
                        let flags = NSEvent.modifierFlags
                        guard !flags.contains(.shift), !flags.contains(.command) else { return }

                        let duration = file.duration ?? 0
                        playback.play(soundFile: file, category: category, startingAt: fraction * duration)
                    },
                    isPlaying: isCurrentlyPlaying
                )
            } else {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.15))
                        Capsule()
                            .fill(Color.accentColor.opacity(0.7))
                            .frame(width: max(0, geometry.size.width * progress))
                    }
                    .frame(height: 3)
                    .frame(maxHeight: .infinity, alignment: .center)
                }
            }
        }
    }
}
