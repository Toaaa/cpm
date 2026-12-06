import SwiftUI

/// NEU (Bibliothek-Feature): Ermöglicht "Type-to-Search" für die
/// Bibliothek-Listen (Musik/Soundeffekte/Medien, siehe
/// `SoundLibraryView`/`MediaAssetsView`) – sobald der Nutzer irgendwo in
/// der Liste zu tippen beginnt, OHNE vorher bewusst in die Suchleiste
/// geklickt zu haben, wird automatisch dorthin fokussiert und das
/// getippte Zeichen sofort übernommen, statt dass die Eingabe ins Leere
/// läuft. Als eigener, kleiner `ViewModifier` statt denselben Key-Handling-
/// Code in jeder der beiden (strukturell identischen) Listen-Views zu
/// duplizieren – gleiches Prinzip wie `LibraryMetadataFilter` für die
/// Filterlogik.
struct TypeToFocusSearchModifier: ViewModifier {
    @Binding var searchText: String
    var isSearchFieldFocused: FocusState<Bool>.Binding
    // NEU (Bugfix, Type-to-Search greift ungewollt in Formularen): Reiner
    // Fokus-Vergleich mit dem Suchfeld reicht nicht aus, um zu erkennen,
    // dass gerade ANDERSWO getippt wird. Zwei Fälle, die
    // `isSearchFieldFocused` allein nicht abdeckt:
    // 1. Andere Textfelder in derselben Liste (z.B. die BPM-Felder im
    //    Header von `SoundLibraryView`/`MediaAssetsView`) – die haben ihr
    //    eigenes `@FocusState`, von dem dieser Modifier nichts weiß.
    // 2. Ein offenes Bearbeiten-Sheet: `.onKeyPress` auf der dahinterliegenden
    //    `List` bleibt auf macOS aktiv, obwohl der Tastatur-Fokus eigentlich
    //    im Sheet liegt (bekanntes SwiftUI/AppKit-Verhalten bei `List` +
    //    `.sheet`) – ohne diesen Schalter landet z.B. jeder Tastendruck im
    //    Metadaten-Editor zusätzlich in der Bibliothek-Suche.
    // Bewusst eine Closure statt eines einzelnen `Bool`/`Binding`, damit
    // aufrufende Views mehrere unabhängige Bedingungen (BPM-Fokus ODER
    // Sheet offen) kombinieren können, ohne diese vorher manuell in einen
    // einzelnen State zusammenführen zu müssen. Default `{ false }`, damit
    // bestehende Aufrufer ohne Anpassung weiterlaufen.
    var isSuppressed: () -> Bool = { false }

    // NEU (Anforderung: Leertaste soll direkt nach dem Start eines Tracks
    // pausieren können, aber sobald wieder getippt wird, wieder ein
    // normales Leerzeichen erzeugen): Eigener, vom AppKit-Fokuszustand
    // BEWUSST UNABHÄNGIGER Merker dafür, ob die Leertaste gerade
    // Play/Pause umschalten soll statt ein Leerzeichen einzutippen. Ein
    // reiner Vergleich mit `isSearchFieldFocused` war dafür nicht robust
    // genug: Nach einem List-Re-Render (z.B. weil sich beim Tippen die
    // gefilterte Trefferliste ändert) kann der tatsächliche
    // AppKit-Fokuszustand unabhängig vom eigentlichen Nutzerverhalten
    // hin- und herspringen. Start: `false` (Leertaste verhält sich
    // normal, richtet sich also nur nach `searchText.isEmpty`).
    @State private var pauseOverrideActive = false

    func body(content: Content) -> some View {
        content
            // NEU: Sobald sich die Suchanfrage IRGENDWIE ändert – egal ob
            // durch das Type-to-Search weiter unten oder durch einen
            // manuellen Klick ins Suchfeld mit anschließendem normalen
            // Tippen –, wird der Pause-Override sofort wieder aufgehoben.
            // Ab dem nächsten Tastendruck verhält sich die Leertaste laut
            // Anforderung wieder wie ein ganz normales Zeichen.
            .onChange(of: searchText) { _, _ in
                pauseOverrideActive = false
            }
            // NEU: Startet ein neuer Track (Play-Button/Waveform-Klick),
            // während die Suche noch Text enthält, soll die Leertaste
            // TROTZDEM sofort pausieren/fortsetzen können, ohne dass man
            // vorher manuell aus dem Suchfeld herausklicken muss – dafür
            // wird hier sowohl der Override aktiviert als auch das
            // Suchfeld aktiv defokussiert. Ist die Suche leer, bleibt
            // beides unangetastet – dort funktioniert die Leertaste
            // ohnehin unabhängig vom Fokus.
            .onChange(of: AudioPlaybackService.shared.currentlyPlayingID) { _, newValue in
                if newValue != nil, !searchText.isEmpty {
                    pauseOverrideActive = true
                    isSearchFieldFocused.wrappedValue = false
                }
            }
            .onKeyPress(phases: .down) { keyPress in
                // NEU (Bugfix): Siehe Kommentar bei `isSuppressed` oben –
                // z.B. BPM-Feld fokussiert oder Bearbeiten-Sheet offen.
                // Ganz vorne geprüft, weil sie für JEDE Taste gilt,
                // inklusive der Leertasten-Sonderbehandlung unten.
                guard !isSuppressed() else { return .ignored }

                // GEÄNDERT (Leertaste: pausieren vs. tippen): Die
                // Entscheidung hängt jetzt NICHT mehr vom aktuellen
                // AppKit-Fokuszustand ab, sondern ausschließlich davon, ob
                // die Suche leer ist ODER der `pauseOverrideActive`-Merker
                // gerade aktiv ist (siehe die beiden `onChange`-Hooks
                // oben). Der `isSearchFieldFocused`-Check bleibt nur noch
                // als reine "WIE trage ich das Leerzeichen ein"-
                // Entscheidung übrig (native TextField-Eingabe vs.
                // manuelles Nachfokussieren+Anhängen), nicht mehr als "OB
                // überhaupt"-Entscheidung.
                if keyPress.characters == " ", keyPress.modifiers.isEmpty || keyPress.modifiers == .shift {
                    if searchText.isEmpty || pauseOverrideActive {
                        AudioPlaybackService.shared.togglePauseResume()
                        return .handled
                    }
                    if isSearchFieldFocused.wrappedValue {
                        return .ignored
                    }
                    isSearchFieldFocused.wrappedValue = true
                    DispatchQueue.main.async {
                        searchText.append(" ")
                    }
                    return .handled
                }

                // Suchfeld ist bereits fokussiert -> das TextField kümmert
                // sich selbst um die Eingabe, hier nichts tun (sonst würde
                // z.B. ein Tastendruck IM Suchfeld hier nochmal
                // "verarbeitet" und das Zeichen doppelt eingefügt).
                guard !isSearchFieldFocused.wrappedValue else { return .ignored }

                // Nur reine, druckbare Zeichen ohne Befehls-Modifier
                // abfangen – Shift ist erlaubt (Großschreibung), aber
                // Cmd/Ctrl/Option NICHT, sonst würden globale Shortcuts
                // (Cmd+W, Cmd+F, Cmd+, ...) hier fälschlich abgefangen und
                // als Sucheingabe missverstanden.
                guard keyPress.modifiers.isEmpty || keyPress.modifiers == .shift else { return .ignored }

                guard let character = keyPress.characters.first,
                      character.isLetter || character.isNumber else { return .ignored }

                isSearchFieldFocused.wrappedValue = true
                // WICHTIG: Text NICHT im selben Schritt setzen wie den
                // Fokus. Würde man beides gleichzeitig setzen, markiert
                // AppKit beim Fokussieren des (dann bereits befüllten)
                // Feldes automatisch dessen kompletten Inhalt – der zweite
                // Tastendruck würde also das gerade erst getippte erste
                // Zeichen wieder überschreiben statt es zu ergänzen. Daher
                // wird der Fokus zuerst gesetzt (selektiert dabei noch das
                // LEERE Feld, also nichts) und der Text erst einen
                // Runloop-Durchlauf später angehängt.
                let typedCharacters = keyPress.characters
                DispatchQueue.main.async {
                    searchText.append(typedCharacters)
                }
                return .handled
            }
    }
}

extension View {
    /// Siehe `TypeToFocusSearchModifier`. `text` ist die Such-`@State`-
    /// Property der jeweiligen View (`searchText` in `SoundLibraryView`,
    /// `filter.searchText` in `MediaAssetsView`), `isFocused` das dazu
    /// passende `@FocusState`, mit dem das Suchfeld per `.focused(...)`
    /// verbunden ist.
    func typeToFocusSearch(
        text: Binding<String>,
        isFocused: FocusState<Bool>.Binding,
        isSuppressed: @escaping () -> Bool = { false }
    ) -> some View {
        modifier(TypeToFocusSearchModifier(searchText: text, isSearchFieldFocused: isFocused, isSuppressed: isSuppressed))
    }
}
