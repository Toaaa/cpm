import SwiftUI
import AppKit

/// NEU (Medien-Überarbeitung): Eine Kachel im Medien-Raster.
///
/// Ersetzt die frühere reine Textzeile. Die Dateien in diesem Bereich sind
/// überwiegend VIDEOMATERIAL (Overlays, Greenscreens, Memes) – dafür ist ein
/// Raster mit sichtbarem Standbild deutlich brauchbarer als eine Namensliste,
/// denn man sucht nach dem BILD, nicht nach dem Dateinamen.
///
/// Was die Kachel kann:
///  1. **Großes Standbild** statt Typ-Symbol (aus QuickLook, gecacht).
///  2. **Durch das Video scrubben**: Beim Überfahren tritt das Standbild
///     zurück und das Bild an der Mausposition erscheint; Leiste und
///     Zeitangabe zeigen die Stelle. Getönt wird dabei nichts – der
///     gemeinsame Player ist fest stummgeschaltet (`VideoScrubController`).
///  3. **Badges** für Dauer, Auflösung und Dateigröße.
///
/// WICHTIG (Aufbau, zwei Entscheidungen):
///
/// *Die Scrub-Anzeige sitzt UNTER dem Bild, nicht darüber.* Ein
/// `AVPlayerLayer` ist eine echte AppKit-Ebene und liegt immer über allem,
/// was SwiftUI im selben Bereich zeichnet – ein Overlay auf dem Bild wäre
/// also vom Videobild verdeckt. Unter dem Bild ist sie immer sichtbar.
/// Damit dabei nichts springt, hat die Fußzeile eine FESTE Höhe: Beim
/// Überfahren wechselt nur ihr Inhalt (Badges ↔ Scrub-Anzeige).
///
/// *Die Kachel liest keine schnell wechselnden Werte.* Position und
/// Uhrzeit ändern sich bei jeder Mausbewegung; sie stecken deshalb
/// ausschließlich in den beiden winzigen Views `ScrubProgressBar` und
/// `ScrubTimeLabel`. Gelesen werden hier nur `isReady`/`activeID` – die
/// wechseln höchstens einmal pro Überfahren.
struct MediaFileTileView: View {

    @Environment(MediaLibraryManager.self) private var libraryManager
    @Environment(VideoScrubController.self) private var scrubController
    // NEU (Bild-Werkstatt): Zum Öffnen des Bildeditors.
    @Environment(\.openWindow) private var openWindow

    let file: MediaFile
    /// NEU (Bugfix, Type-to-Search): Ein offenes Bearbeiten-Fenster muss die
    /// Tastatur-Erfassung der Bibliothek aussetzen.
    @Binding var isEditorSheetPresented: Bool
    /// NEU (Inline-Umbenennen), GEÄNDERT (Wunsch 2026-10-02): Liegt NICHT mehr
    /// als eigener Zustand IN der Kachel, sondern beim ELTERNTEIL
    /// (`MediaAssetsView`). Nur so kann die Eingabetaste von außen den
    /// Umbenennen-Modus starten (siehe `KeyboardActionController`) – aus einer
    /// Kachel heraus gibt es keinen Weg dorthin.
    @Binding var isRenamingTitle: Bool
    /// NEU (Bugfix „ein Mausklick bewirkt nichts"): Ist genau DIESE Kachel
    /// gerade ausgewählt? Kam mit der Umstellung auf das Raster abhanden –
    /// die Kacheln reagierten danach nur noch auf den Doppelklick, ein
    /// einfacher Klick tat gar nichts, und damit ließ sich im Medien-Tab
    /// nichts mehr auswählen.
    var isSelected: Bool = false
    /// Wird bei einem einfachen Klick gerufen – der Aufrufer merkt sich die
    /// Auswahl (siehe `MediaAssetsView.selectedFileIDs`).
    var onSelect: () -> Void = {}
    /// NEU (Mehrfachauswahl, 2026-09-30): Anzahl der markierten Dateien und
    /// die gemeinsame Umbenennung. Der Menüeintrag erscheint nur an einer
    /// Kachel, die selbst Teil der Auswahl ist – sonst böte das Menü einer
    /// unmarkierten Datei eine Umbenennung fremder Dateien an.
    var multiSelectionCount: Int = 0
    var onMultiRename: (() -> Void)? = nil
    /// NEU (Mehrfachauswahl): gemeinsames Bearbeiten (Gemischt-Prinzip).
    var onMultiEdit: (() -> Void)? = nil
    @State private var thumbnail: NSImage?
    @State private var info: MediaFileInfoProvider.Info?
    @State private var isHovering = false
    @State private var showingEditor = false
    @State private var showingDeleteAlert = false
    /// NEU: Die Klick-Erkennung dieser Kachel – ein einfacher Klick wählt aus,
    /// der zweite Klick innerhalb der System-Doppelklickzeit öffnet die Datei
    /// (siehe `handleClick()`).
    ///
    /// ⚠️ GEÄNDERT (2026-10-03): Vorher stand hier eine eigene Zeitmessung.
    /// Warum die nicht genügt, steht in `ClickSequenceDetector` (dort auch der
    /// gemeldete Fehler aus der Projektliste). Auf dieser Kachel wäre die
    /// Wirkung sogar unangenehmer gewesen: Ein einfacher Klick hätte die Datei
    /// im externen Player geöffnet.
    @State private var clicks = ClickSequenceDetector()

    private var kind: MediaFileKind { MediaFileKind.from(fileName: file.fileName) }

    private var fileURL: URL {
        FileSystemService.shared.mediaFileURL(fileName: file.fileName)
    }

    /// Zeigt die Kachel gerade das bewegte Bild dieses Videos? Wechselt nur
    /// beim Überfahren bzw. wenn das Video bereit wird – siehe
    /// Typ-Kommentar.
    private var isShowingVideo: Bool {
        isHovering
            && kind == .video
            && scrubController.isReady
            && scrubController.activeID == file.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            preview
            titleRow
            footerRow
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(kind.accentColor.opacity(isHovering ? 0.06 : 0))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    strokeColor,
                    lineWidth: isSelected ? 2 : (isHovering ? 1.5 : 1)
                )
        )
        .shadow(color: .black.opacity(isHovering ? 0.13 : 0), radius: isHovering ? 8 : 0, y: isHovering ? 4 : 0)
        .scaleEffect(isHovering ? 1.012 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.74), value: isHovering)
        .animation(.easeOut(duration: 0.15), value: isSelected)
        .contentShape(Rectangle())
        // NEU (2026-09-29): Textauswahl in der Kachel abschalten – in einer
        // ziehbaren Kachel soll ein Druck mit anschließender Bewegung nicht
        // den Titel markieren.
        //
        // Hinweis: Das war NICHT die Ursache dafür, dass der Drag in der
        // Musik-Zeile nur von der Waveform aus ging (siehe
        // `SoundfileRowView` für die tatsächliche Ursache). Diese Kachel
        // war ohnehin nie betroffen – sie trägt über die GANZE Fläche eine
        // Tap-Geste (siehe die Zeile darunter) und beansprucht den Druck
        // damit selbst.
        .textSelection(.disabled)
        // NUR EIN Tap-Handler – siehe `handleClick()` für den Grund.
        .onTapGesture { handleClick() }
        // GEÄNDERT (2. Bugfix „Premiere Pro nimmt Bibliotheks-Dateien nicht
        // an"): Der Drag läuft jetzt über eine echte macOS-Drag-Session mit
        // der Datei-URL als Pasteboard-Inhalt statt über SwiftUIs
        // `.onDrag`. Grund und Messung: siehe `Services/FileDragArea.swift`.
        //
        // `onDragStart: onSelect` erhält das bisherige Verhalten, dass das
        // Anfassen einer Kachel sie auswählt – vorher stand dieser Aufruf am
        // Anfang der alten `dragItemProvider()`. Er hängt jetzt am
        // TATSÄCHLICHEN Beginn des Ziehens, nicht schon am Drücken: Ein
        // reiner Klick wählt über `handleClick()` aus, und bei einem Klick
        // soll kein zweiter, doppelter Auswahlvorgang laufen.
        .background(
            FileDragAnchor(fileURL: draggedFileURL, onDragStart: onSelect)
                // NEU (Bugfix 2026-09-30, „es wird das ausgewählte Video
                // gezogen"): eigene Identität pro Kachel.
                //
                // WARUM: Eine `NSViewRepresentable` legt eine echte AppKit-View
                // im View-Baum an, und SwiftUI darf solche Views zwischen den
                // Elementen eines `LazyVGrid` WIEDERVERWENDEN, solange es sie
                // für dieselbe Ansicht hält. Unsere Fläche HÄLT die Datei-URL
                // aber in einer Closure – eine wiederverwendete View würde
                // also weiterhin die URL der vorigen Kachel liefern. Genau so
                // sah der Fehler aus: Man zieht eine andere Kachel und es
                // kommt die zuvor angeklickte (ausgewählte) Datei heraus.
                //
                // `.id(file.id)` gibt jeder Kachel ihre eigene Identität und
                // schließt die Wiederverwendung damit aus. Die ID ist stabil
                // (die Datei-UUID), es wird also nichts unnötig neu gebaut.
                .id(file.id)
        )
        .contextMenu { contextMenu }
        .sheet(isPresented: $showingEditor) {
            MediaFileMetadataEditorView(file: file)
        }
        .onChange(of: showingEditor) { _, _ in syncTypingSuppression() }
        .onChange(of: isRenamingTitle) { _, _ in syncTypingSuppression() }
        .alert("Datei wirklich löschen?", isPresented: $showingDeleteAlert) {
            Button("Abbrechen", role: .cancel) {}
            Button("Löschen", role: .destructive) {
                libraryManager.deleteMediaFile(id: file.id)
            }
        } message: {
            Text("„\(file.title)" + "“ wird in den Papierkorb gelegt.")
        }
        .task(id: fileURL) {
            let result = await AssetThumbnailProvider.shared.thumbnail(for: fileURL, maxPixelSize: 520)
            guard !Task.isCancelled else { return }
            thumbnail = result
        }
        // Small file badges must not wait for an expensive video preview.
        // URL identity also restarts loading after a file/folder rename.
        .task(id: fileURL) {
            let result = await MediaFileInfoProvider.shared.info(for: fileURL, kind: kind)
            guard !Task.isCancelled else { return }
            info = result
        }
        // Verschwindet die Kachel aus dem Raster (Scrollen, Filter), darf
        // kein Video weiterlaufen.
        .onDisappear {
            if isHovering {
                isHovering = false
                scrubController.pauseScrubbing()
            }
        }
    }

    // MARK: - Standbild / Video

    private var preview: some View {
        ZStack {
            // Schwarzer Grund: Bei anderem Seitenverhältnis entstehen so
            // saubere Ränder statt eines durchscheinenden Hintergrunds.
            Color.black

            if let thumbnail {
                Image(nsImage: thumbnail)
                    .smoothlyScaled()
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // Wird beim Scrubben ausgeblendet. Das ist NICHT nur
                    // Kosmetik: Falls die AppKit-Ebene des Videos doch
                    // einmal unter dem gezeichneten Inhalt landen sollte,
                    // wäre das Standbild sonst im Weg.
                    .opacity(isShowingVideo ? 0 : 1)
            } else {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                    .opacity(isShowingVideo ? 0 : 1)
            }

            if isShowingVideo {
                VideoPlayerLayerView(player: scrubController.avPlayer)
            }

            // Nur das Dauer-Etikett; die Scrub-Anzeige sitzt in der Fußzeile.
            // Ausgeblendet, während das Video läuft – dann zeigt die
            // Fußzeile die Position UND die Gesamtdauer.
            if !isShowingVideo {
                VStack {
                    Spacer(minLength: 0)
                    HStack(alignment: .bottom) {
                        Spacer(minLength: 0)
                        if let duration = info?.formattedDuration, kind == .video || kind == .audio {
                            pill(duration, systemImage: "clock")
                        }
                        if kind == .video {
                            // Auffindbarkeit: Ohne diesen Hinweis wüsste
                            // niemand, dass man das Video überfahren kann.
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.leading, 2)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.bottom, 6)
                    .background(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.55)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 40)
                        .allowsHitTesting(false)
                        .offset(y: 0)
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .background(
            PointerTrackingArea { point, size, hovered in
                handlePointer(point: point, size: size, hovered: hovered)
            }
        )
    }

    // MARK: - Titel

    private var titleRow: some View {
        // GEÄNDERT (Inline-Umbenennen): Der Titel wird an Ort und Stelle
        // bearbeitbar statt in einem eigenen Fenster – mit genau der Schrift,
        // Ausrichtung und Zeilenbegrenzung des Anzeigetexts. Umbenannt wird
        // nur der TITEL im Modell; die Datei auf der Festplatte heißt
        // weiterhin `file.fileName` (so wie schon bisher beim Umbenennen über
        // den Metadaten-Editor).
        InlineRenameText(
            text: file.title,
            font: .appFont(size: 12),
            lineLimit: 2,
            isEditing: $isRenamingTitle,
            onCommit: { newTitle in
                libraryManager.renameMediaFile(id: file.id, newTitle: newTitle)
            }
        )
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Fußzeile (feste Höhe: Badges ODER Scrub-Anzeige)

    private var footerRow: some View {
        HStack(spacing: 4) {
            if isHovering, kind == .video {
                // Scrub-Modus: Position, Gesamtdauer und Leiste.
                ScrubTimeLabel(controller: scrubController, totalDuration: info?.duration)
                ScrubProgressBar(controller: scrubController)
            } else {
                if let resolution = info?.formattedResolution {
                    smallBadge(resolution)
                }
                if let size = info?.formattedSize {
                    smallBadge(size)
                }
                if info?.formattedResolution == nil, info?.formattedSize == nil {
                    smallBadge(kind.title)
                }
                // GEÄNDERT (Medien-Überarbeitung, 2026-10-02): Hier stand das
                // erste Genre. An seine Stelle tritt das Ablagefach – und zwar
                // nur, wenn eines gewählt ist: „Ohne Kategorie" ist der
                // Normalfall und würde in JEDER Kachel nur Rauschen erzeugen.
                if file.category != .uncategorized {
                    categoryBadge
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 15)
    }

    /// NEU (Medien-Überarbeitung, 2026-10-02): Das Ablagefach als kleines
    /// Etikett mit Symbol – in derselben Farbe wie in der Fächer-Leiste, damit
    /// man beides zusammenbringt.
    private var categoryBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: file.category.symbolName)
                .font(.system(size: 8))
            Text(file.category.title)
                .font(.appFont(size: 9))
                .lineLimit(1)
        }
        .foregroundStyle(LibraryBadgeStyling.categoryColor(file.category))
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(LibraryBadgeStyling.categoryColor(file.category).opacity(0.15))
        .clipShape(Capsule())
        .help("Kategorie: \(file.category.title)")
    }

    // MARK: - Mausereignisse

    /// Läuft bei JEDER Mausbewegung über der Vorschau. Wichtig: `isHovering`
    /// wird nur bei einem echten WECHSEL geschrieben – die laufende Position
    /// geht ausschließlich an den Scrub-Controller, damit die Kachel beim
    /// Ziehen nicht dauernd neu gebaut wird.
    ///
    /// ZUSÄTZLICHE PRÜFUNG: Ein "überfahren" wird nur angenommen, wenn der
    /// gemeldete Punkt wirklich INNERHALB dieser Kachel liegt. Das ist die
    /// zweite Absicherung gegen den Fall "eine Kachel wird überfahren, alle
    /// leuchten auf": Meldet das System ein Betreten, während die Kachel
    /// noch gar nicht an ihrer endgültigen Stelle liegt, landet der
    /// umgerechnete Punkt außerhalb ihrer eigenen Grenzen – und wird hier
    /// verworfen.
    private func handlePointer(point: CGPoint, size: CGSize, hovered: Bool) {
        // Kleine Reserve nach außen (dieselbe Größe wie
        // `PointerTrackingArea.geometryTolerance`): Die Kachel skaliert beim
        // Überfahren minimal, deshalb kann der umgerechnete Punkt um ein bis
        // zwei Punkt neben der wahren Lage liegen. Diese Prüfung soll grobe
        // Fehlmeldungen abfangen (Kachel liegt noch nicht an ihrer
        // endgültigen Stelle) – sie soll nicht auf den Punkt genau
        // entscheiden, sonst flackert der Hover an den Kachelrändern.
        let tolerance: CGFloat = 6
        let isInside = hovered
            && size.width > 1
            && size.height > 1
            && point.x >= -tolerance
            && point.x <= size.width + tolerance
            && point.y >= -tolerance
            && point.y <= size.height + tolerance

        if isInside != isHovering {
            isHovering = isInside
            if isInside {
                beginHover()
            } else {
                scrubController.pauseScrubbing()
            }
        }

        guard isInside, kind == .video else { return }
        scrubController.scrub(toFraction: point.x / size.width)
    }

    private func beginHover() {
        guard kind == .video else { return }
        scrubController.begin(id: file.id, url: fileURL)
    }

    // MARK: - Aktionen

    /// Einfacher Klick: auswählen. Zweiter Klick innerhalb der
    /// System-Doppelklickzeit: öffnen.
    ///
    /// WARUM NICHT ZWEI `.onTapGesture` (einmal `count: 1`, einmal
    /// `count: 2`)? Weil die Auswahl dann erst NACH Ablauf der
    /// Doppelklickzeit gemeldet wird – die Einfach-Variante muss so lange
    /// warten, ob noch ein zweiter Klick kommt, bevor sie sich entscheidet.
    /// Genau das war die gemeldete Trägheit: „bestimmt eine halbe Sekunde
    /// Verzögerung bis der blaue Rahmen erscheint" (eine halbe Sekunde ist
    /// die übliche Doppelklickzeit des Systems).
    ///
    /// Mit der eigenen Zeitmessung reagiert die Auswahl SOFORT, und der
    /// zweite Klick öffnet die Datei – genau wie im Finder. Die Grenze kommt
    /// aus den Systemeinstellungen (`NSEvent.doubleClickInterval`), damit
    /// sich die Kachel wie der restliche Mac verhält.
    private func handleClick() {
        // NEU (Inline-Umbenennen): Während der Titel bearbeitet wird, sind
        // Klicks auf der Kachel bedeutungslos – sonst würde ein Doppelklick
        // (der beim Bearbeiten z.B. ein Wort markiert) die Datei öffnen und
        // den Nutzer mitten aus der Eingabe werfen.
        guard !isRenamingTitle else { return }

        // GEÄNDERT (2026-10-03): Die Erkennung liegt in
        // `ClickSequenceDetector` – siehe die ausführliche Begründung dort.
        // Ziel ist der DATEINAME: Bleibt die Kachel stehen, während die
        // Bibliothek eine andere Datei an dieselbe Stelle setzt, sollen die
        // Klicks der vorigen Datei nicht weiterzählen.
        switch clicks.register(target: file.fileName) {
        case .ignored:
            // Derselbe Klick, ein zweites Mal zugestellt: nichts tun.
            return
        case .singleClick:
            onSelect()
        case .secondClick:
            // Wie bisher: Die Auswahl passiert bei JEDEM Klick, das Öffnen
            // nur beim zweiten.
            onSelect()
            openFile()
        }
    }

    /// Rahmenfarbe der Kachel: Auswahl schlägt Hover (kräftige
    /// Akzentfarbe statt der gedämpften Hover-Tönung), sonst die neutrale
    /// graue Linie. Ausgelagert, weil sie an einer Stelle drei Fälle
    /// unterscheidet.
    private var strokeColor: Color {
        if isSelected { return .accentColor }
        if isHovering { return kind.accentColor.opacity(0.6) }
        return Color.gray.opacity(0.18)
    }

    /// Öffnet die Datei mit der macOS-Standard-App. `mediaFolderURL` liegt
    /// außerhalb der Sandbox, daher – wie bei allen anderen Zugriffen auf
    /// den Media Ordner – kurzzeitig der Security-Scope.
    private func openFile() {
        guard let mediaFolderURL = BookmarkService.shared.mediaFolderURL else { return }

        // ⚠️ GEÄNDERT (2026-10-02): über `ExternalOpener` – der Player (mpv,
        // QuickTime, VLC) wurde hier synchron gestartet, und diese Kachel
        // gehörte damit zu den Stellen, an denen die Oberfläche bis zum
        // fertigen Start des anderen Programms stand.
        //
        // ⚠️ Der Scope wird NICHT mehr hier geschlossen, sondern dem Öffner
        // übergeben: Seit dieser asynchron arbeitet, wäre er sonst wieder
        // geschlossen, bevor das andere Programm überhaupt gestartet ist.
        ExternalOpener.open(fileURL, holdingScopeOf: mediaFolderURL)
    }

    /// GEÄNDERT (2. Bugfix „Premiere Pro nimmt Bibliotheks-Dateien nicht
    /// an"): Liefert nur noch die Datei-URL. Den Drag-Inhalt selbst baut
    /// nicht mehr diese Kachel, sondern
    /// `FileDragAnchorView.startDragSession` (siehe
    /// `Services/FileDragArea.swift` – dort steht die Messung, die belegt,
    /// warum ein `NSItemProvider` nicht genügt und warum der erste Anlauf
    /// (`FileDragPayload`) die Ursache nicht getroffen hat).
    ///
    /// Der Security-Scope des Media Ordners wird weiterhin NICHT geöffnet:
    /// Es wird keine Datei gelesen, sondern nur ihr PFAD weitergegeben – die
    /// entgegennehmende App öffnet die Datei später selbst über diesen Pfad.
    ///
    /// Die Auswahl beim Anfassen (`onSelect()`) ist in den
    /// `onDragStart`-Parameter des Ankers gewandert – siehe dort.
    private func draggedFileURL() -> URL? {
        // Ohne bekannten Media Ordner lässt sich der Pfad gar nicht bilden –
        // `FileSystemService.mediaFileURL` liefert dann einen
        // Platzhalterpfad, der als Drag-Inhalt nur Verwirrung stiftet.
        guard BookmarkService.shared.mediaFolderURL != nil else { return nil }

        return fileURL
    }

    /// NEU (Inline-Umbenennen): Fasst die beiden Gründe zusammen, aus denen
    /// die Bibliothek gerade KEINE Tastatureingaben abfangen darf – siehe die
    /// beiden `onChange`-Einhängepunkte im `body`. Ohne das würde jedes
    /// getippte Zeichen stattdessen die Suche füllen.
    private func syncTypingSuppression() {
        isEditorSheetPresented = showingEditor || isRenamingTitle
    }

    private func revealInFinder() {
        guard let mediaFolderURL = BookmarkService.shared.mediaFolderURL else { return }
        let access = mediaFolderURL.startAccessingSecurityScopedResource()
        defer { if access { mediaFolderURL.stopAccessingSecurityScopedResource() } }

        FileSystemService.shared.revealInFinder(urls: [fileURL])
    }

    /// NEU: Für Bestellungen, Skripte oder die Ablage im Finder ist der reine
    /// Dateiname oft genau das, was man braucht.
    private func copyFileName() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(file.fileName, forType: .string)
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Öffnen") { openFile() }
        // NEU (Inline-Umbenennen): Statt eines Extra-Fensters wird der Titel
        // direkt in der Kachel bearbeitbar.
        Button("Umbenennen...") { isRenamingTitle = true }
        Button("Bearbeiten...") { showingEditor = true }
        // NEU (Bild-Werkstatt): Nur bei Bildern – bei einem Video oder einer
        // Audiodatei gäbe es im Bildeditor nichts zu tun.
        if kind == .image {
            Button("Bild bearbeiten …") {
                openWindow(
                    id: ImageEditorWindow.sceneID,
                    value: ImageEditorLaunch.externalFile(url: fileURL)
                )
            }
        }
        // NEU (Medien-Überarbeitung, 2026-10-02): Das Fach auch hier anbieten.
        // Das Kontextmenü ist der Ort, an dem man EINE Datei einsortiert, ohne
        // sie auf die Leiste zu ziehen – und der einzige, der auch bei
        // ausgeblendetem Fach noch funktioniert.
        Menu("Kategorie") {
            ForEach(MediaCategory.allCases) { category in
                Button {
                    libraryManager.setMediaCategory(ids: [file.id], category: category)
                } label: {
                    if file.category == category {
                        Label(category.title, systemImage: "checkmark")
                    } else {
                        Text(category.title)
                    }
                }
            }
        }
        // NEU (Mehrfachauswahl): Gemeinsame Aktion für alle markierten Dateien.
        // Die Nummerierung folgt der Reihenfolge des Markierens (siehe
        // `MultiRenamePlanner`).
        if multiSelectionCount > 1, isSelected, let onMultiRename {
            Divider()
            Button("\(multiSelectionCount) Dateien umbenennen …") { onMultiRename() }
            if let onMultiEdit {
                Button("\(multiSelectionCount) Dateien bearbeiten …") { onMultiEdit() }
            }
        }
        Divider()
        Button("Im Finder anzeigen") { revealInFinder() }
        Button("Dateinamen kopieren") { copyFileName() }
        Divider()
        Button("Löschen", role: .destructive) { showingDeleteAlert = true }
    }

    // MARK: - Badges

    private func smallBadge(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(.appFont(size: 9))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15))
            .clipShape(Capsule())
            .lineLimit(1)
    }

    private func pill(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .bold))
            Text(text)
                .font(.appFont(size: 10, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(.black.opacity(0.45)))
    }
}

// MARK: - Scrub-Leiste und Zeitangabe

/// NEU: Fortschritt der Scrub-Position.
///
/// Liest `fraction` aus dem Controller – dadurch wird beim Ziehen nur DIESE
/// kleine Ansicht neu ausgewertet (siehe Typ-Kommentar der Kachel).
private struct ScrubProgressBar: View {

    let controller: VideoScrubController

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                Capsule()
                    .fill(MediaFileKind.video.accentColor)
                    .frame(width: max(4, proxy.size.width * controller.fraction))
            }
        }
        .frame(height: 3)
    }
}

/// NEU: "0:42 / 1:40" – liest `currentSeconds` aus dem Controller (siehe
/// `ScrubProgressBar`).
private struct ScrubTimeLabel: View {

    let controller: VideoScrubController
    let totalDuration: TimeInterval?

    var body: some View {
        Text(text)
            .font(.appFont(size: 9, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(MediaFileKind.video.accentColor)
            .lineLimit(1)
            .fixedSize()
    }

    private var text: String {
        let total = controller.duration > 0 ? controller.duration : (totalDuration ?? 0)
        let current = Self.formatted(controller.currentSeconds)
        guard total > 0 else { return current }
        return "\(current) / \(Self.formatted(total))"
    }

    private static func formatted(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
