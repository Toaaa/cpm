import SwiftUI

/// NEU (Bibliothek-Feature, Phase 9): Unterscheidet die drei Bereiche
/// innerhalb des Bibliothek-Modus. Bewusst ein eigenes, simples Enum statt
/// `SoundFileCategory` direkt zu verwenden – "Medien" ist keine
/// `SoundFileCategory` (kein `SoundFile`, siehe `MediaLibraryTypes.swift`),
/// daher braucht es hier eine eigene, etwas breitere Unterscheidung.
enum LibraryTab: CaseIterable {
    case music
    case soundEffects
    case media

    var title: String {
        switch self {
        case .music: return "Musik"
        case .soundEffects: return "Soundeffekte"
        case .media: return "Medien"
        }
    }

    var iconName: String {
        switch self {
        case .music: return "music.note"
        case .soundEffects: return "waveform"
        case .media: return "doc.on.doc"
        }
    }
}

/// GEÄNDERT (Layout-Überarbeitung): War vorher EIN Container mit
/// Segmented-Picker oben + Inhalt darunter, alles in der mittleren Spalte
/// der `NavigationSplitView`. Jetzt stattdessen eine reine, vertikale
/// Auswahlliste ("Musik"/"Soundeffekte"/"Medien") – analog zur
/// Kundenliste in `SidebarView` – die in der MITTLEREN Spalte (`content:`
/// in `ContentView`) angezeigt wird. Der eigentliche Inhalt (Player/Liste/
/// Filter, siehe `SoundLibraryView`/`MediaAssetsView`) läuft jetzt in der
/// RECHTEN Spalte (`detail:` in `ContentView`) – exakt wie bei "Kunde
/// auswählen -> Projekte/Details erscheinen rechts" im normalen Modus.
/// Die Auswahl selbst (`selectedTab`) lebt deshalb nicht mehr hier, sondern
/// als `@State` in `ContentView` und wird als `@Binding` hereingereicht,
/// damit sowohl diese Liste als auch die Detail-Spalte in `ContentView`
/// darauf zugreifen können.
struct LibraryTabListView: View {
    @Binding var selectedTab: LibraryTab

    var body: some View {
        List {
            ForEach(LibraryTab.allCases, id: \.self) { tab in
                let isSelected = selectedTab == tab

                HStack(spacing: 8) {
                    Image(systemName: tab.iconName)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text(tab.title)
                        .font(.appFont(size: 14))
                    Spacer()
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
                // Gleiches manuelles Selection-Muster wie überall sonst in
                // der App (siehe SidebarView) statt `List(selection:)` –
                // konsistent zur restlichen App, u.a. weil `List(selection:)`
                // einen erneuten Klick auf die bereits ausgewählte Zeile auf
                // macOS gar nicht erst als Änderung durchreicht.
                .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
                .cornerRadius(4)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        selectedTab = tab
                    }
                )
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 34)
        .navigationTitle("Bibliothek")
    }
}
