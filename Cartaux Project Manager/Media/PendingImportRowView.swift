import SwiftUI

/// NEU (Performance-Überarbeitung, Import): Platzhalter-Zeile für eine
/// Audiodatei, deren Hash-Prüfung/Kopiervorgang (siehe
/// `MediaLibraryManager.importSoundFiles`) noch läuft. Wird VOR dem
/// eigentlichen `SoundFile`-Eintrag angezeigt, damit ein Import sofort
/// sichtbar wird, statt dass die Liste während des (potentiell
/// langsamen) Kopierens scheinbar untätig bleibt. Rein darstellend, kein
/// eigener State – `MediaLibraryManager.pendingSoundImports` ist die
/// einzige Quelle der Wahrheit.
struct PendingImportRowView: View {
    let displayName: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.appFont(size: 13))
                    .lineLimit(1)
                Text("Wird importiert...")
                    .font(.appFont(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .opacity(0.6)
    }
}
