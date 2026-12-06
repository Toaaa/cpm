//
//  ExternalSearchRowView.swift
//  Cartaux Project Manager
//
//  NEU (YouTube-Suche, 2026-10-02): Der Eintrag „Auf YouTube suchen: …" in den
//  Bibliothek-Listen.
//

import SwiftUI

/// Ein Listen-Eintrag, der die aktuelle Suche nach draußen gibt.
///
/// ⚠️ WARUM DAS AUSSEHEN ANDERS IST ALS BEI DEN ANDEREN ZEILEN: Hier liegt
/// nichts in der Bibliothek. Wäre der Eintrag so gestaltet wie ein Treffer,
/// würde man ihn für eine gefundene Datei halten – und sich wundern, warum
/// Abspielen oder Umbenennen nicht geht. Deshalb: das Marken-Logo statt eines
/// Dateisymbols, gedämpfte Schrift, und ein Satz darunter, der sagt, was
/// passiert.
struct ExternalSearchRowView: View {

    let query: String
    var target: ExternalSearchService.Target = .youTube
    let action: () -> Void

    private var displayQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        // ⚠️ EIN BUTTON, KEINE TAP-GESTE: Diese Zeile liegt ebenfalls in einer
        // `List` (NSTableView). Eine Geste auf der Zeile würde dort – wie bei
        // den Soundzeilen gelernt – nicht zuverlässig ankommen (der Druck fällt
        // durch an die Zeilenverfolgung von AppKit). Ein Button bekommt seinen
        // Klick dagegen immer.
        Button {
            action()
        } label: {
            HStack(spacing: 10) {
                ExternalSearchTargetIcon(target: target, size: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Auf \(target.displayName) suchen: „\(displayQuery)“")
                        .font(.appFont(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("Öffnet die Suche im Browser. Nichts davon landet in der Bibliothek.")
                        .font(.appFont(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sucht „\(displayQuery)" + "“ bei \(target.displayName) – im Standardbrowser")
    }
}

/// Das Symbol eines Suchziels – Marken-Logo, wo es eines gibt, sonst ein
/// SF-Symbol.
///
/// Eine einzige Stelle, damit das Logo überall identisch erscheint (dasselbe
/// Prinzip wie `MoneySourceIcon` für die Geldquellen). Wird das Logo
/// ausgetauscht, ändert sich das an genau einem Ort.
struct ExternalSearchTargetIcon: View {

    let target: ExternalSearchService.Target
    var size: CGFloat = 18

    var body: some View {
        if let brandIconName = target.brandIconName {
            // ⚠️ HIER BEWUSST KEIN `.foregroundStyle(.secondary)`: Das Logo ist
            // ein farbiges Markenbild. Ein Tint färbt es flächig grau ein –
            // dann wäre es kein YouTube-Logo mehr, sondern ein grauer Fleck.
            //
            // Das Bild ist QUER (640×443), kein Quadrat. `.fit` zeichnet es
            // deshalb 18×12,5 pt groß, mittig im Rahmen. Der Rahmen bleibt
            // trotzdem quadratisch, damit die Textspalte bei allen Zielen an
            // derselben Kante beginnt.
            Image(brandIconName)
                .smoothlyScaled()
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: target.symbolName)
                .font(.system(size: size * 0.72))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}
