import SwiftUI

/// NEU (Mehrfach-Genres/-Stimmungen): Gemeinsame kleine Editor-Komponente
/// für eine Liste von Freitext-Werten (Genres ODER Stimmungen) – genutzt
/// von `SoundFileMetadataEditorView` und `MediaFileMetadataEditorView`
/// (je zweimal, einmal für Genre, einmal für Stimmung). Gleiches Prinzip
/// wie `LibraryMetadataFilter` für die Filterlogik: einmal implementiert
/// statt in beiden strukturell identischen Editoren dupliziert.
///
/// Pro Eintrag ein `TextField` + ein "–"-Button zum Entfernen dieser
/// Zeile, darunter ein "+"-Button, der eine neue leere Zeile anhängt und
/// direkt dorthin fokussiert. Keine Dedupe-Logik – doppelte Werte sind
/// erlaubt. Leere Zeilen werden hier NICHT herausgefiltert (das passiert
/// erst beim Speichern in der jeweiligen Editor-View), damit während der
/// Eingabe kurzzeitig ein leeres Feld bestehen kann, ohne sofort wieder
/// zu verschwinden.
struct TagListEditorView: View {
    let label: String
    @Binding var values: [String]

    @FocusState private var focusedIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.appFont(size: 12))
                .foregroundStyle(.secondary)

            ForEach(values.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    TextField(label, text: $values[index])
                        .focused($focusedIndex, equals: index)
                    Button {
                        values.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                values.append("")
                // Neue Zeile direkt fokussieren, damit der Nutzer sofort
                // lostippen kann, ohne extra hineinklicken zu müssen.
                focusedIndex = values.count - 1
            } label: {
                Label("Hinzufügen", systemImage: "plus.circle")
                    .font(.appFont(size: 12))
            }
            .buttonStyle(.plain)
        }
    }
}
