//
//  InvoicePDFDragModifier.swift
//  Cartaux Project Manager
//
//  NEU 2026-09-30: Rechnungen direkt als PDF aus dem Programm ziehen.
//

import AppKit
import SwiftUI

/// Legt die Rechnung beim Ziehen als echte PDF-Datei ab und gibt deren
/// Adresse zurück – die Datei IST dann der Drag-Inhalt.
///
/// ⚠️ WARUM ALS DATEI UND NICHT ALS ROHDATEN:
/// Ein Empfänger außerhalb des Programms (Mail, Finder, …) will eine DATEI
/// haben. Ein bloßes Versprechen („die Daten kommen gleich auf Anfrage“)
/// versteht der Finder, Mail aber nicht – dieselbe Ursache, die in dieser
/// Sitzung schon den Drag nach Premiere Pro verhindert hat. Deshalb wird die
/// Rechnung in eine fertige PDF-Datei geschrieben und DIESE gezogen. Damit
/// landet sie in Mail als Anhang, im Finder als Datei und in jedem anderen
/// Programm als PDF.
///
/// ⚠️ WARUM BEI JEDEM ZIEHEN NEU ERZEUGT:
/// Eine zwischengespeicherte Datei könnte veralten (Rechnung geändert, PDF
/// noch alt) – und dann würde man beim Ziehen eine falsche Rechnung
/// verschicken. Das Erzeugen dauert Bruchteile einer Sekunde, weil
/// `InvoicePDFExporter` dieselbe Ansicht rendert, die ohnehin schon auf dem
/// Bildschirm steht.
enum InvoicePDFDrag {

    /// Ordner für die beim Ziehen erzeugten PDF-Dateien.
    private static var folderURL: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CartauxRechnungen", isDirectory: true)
    }

    /// Wie lange eine beim Ziehen erzeugte Datei liegen bleiben darf.
    /// Danach wird sie beim nächsten Erzeugen entfernt.
    private static let keepSeconds: TimeInterval = 24 * 60 * 60

    /// Erzeugt die PDF-Datei zu dieser Rechnung (oder überschreibt sie) und
    /// gibt ihre Adresse zurück. `nil`, wenn sich keine Datei schreiben ließ.
    static func pdfFileURL(for invoice: Invoice) -> URL? {
        let folder = folderURL
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let url = folder.appendingPathComponent(sanitizedFileName(for: invoice))
        InvoicePDFExporter.export(invoice: invoice, to: url)

        // Nicht unbegrenzt wachsen lassen: Der Ordner liegt im
        // Zwischenspeicher, und ein Programm, das dort nie aufräumt, fällt
        // irgendwann auf.
        removeStaleFiles(in: folder)

        // ⚠️ Wenn hier nichts steht, kommt beim Ziehen GAR NICHTS heraus –
        // der Drag würde stumm nicht starten. Deshalb wird der Fehlerfall
        // ausdrücklich protokolliert (Diagnose-Datei siehe `FileDragTrace`),
        // statt still zu scheitern.
        guard fileManager.fileExists(atPath: url.path) else {
            print("InvoicePDFDrag: PDF für Rechnung \(invoice.number) ließ sich nicht erzeugen (\(url.path))")
            FileDragTrace.write("RECHNUNG-PDF FEHLER \(invoice.number)")
            return nil
        }
        FileDragTrace.write("RECHNUNG-PDF erzeugt \(url.lastPathComponent)")
        return url
    }

    /// „Rechnung 2026-014.pdf“. Schrägstriche und Doppelpunkte müssen raus –
    /// ein Name mit „/“ wäre kein Dateiname, sondern ein Pfad.
    private static func sanitizedFileName(for invoice: Invoice) -> String {
        let raw = "Rechnung \(invoice.number)"
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? "Rechnung" : cleaned) + ".pdf"
    }

    private static func removeStaleFiles(in folder: URL) {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let deadline = Date().addingTimeInterval(-keepSeconds)
        for url in contents {
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate else { continue }
            if modified < deadline {
                try? fileManager.removeItem(at: url)
            }
        }
    }
}

// MARK: - Der Modifier

private struct InvoicePDFDragModifier: ViewModifier {
    let invoice: Invoice
    let claimsMousePress: Bool

    func body(content: Content) -> some View {
        // Der Anker hält die Datei-URL als Closure und wird beim Ziehen
        // gefragt – die PDF-Datei entsteht also erst dann, und immer frisch.
        // `.id` gibt der AppKit-Fläche eine feste Identität, damit SwiftUI
        // sie nicht zwischen Zeilen wiederverwendet (sonst könnte die
        // Rechnung der Nachbarzeile herauskommen – siehe die Begründung in
        // `Media/MediaFileTileView.swift`).
        let withAnchor = content.background(
            FileDragAnchor(fileURL: { InvoicePDFDrag.pdfFileURL(for: invoice) })
                .id(invoice.id)
        )

        if claimsMousePress {
            // ⚠️ NUR für Flächen OHNE eigene Geste (hier: das Rechnungspapier
            // im Detailbereich). Dort muss der Mausdruck beansprucht werden,
            // sonst fällt er an AppKit durch und der Drag-Beobachter sieht
            // die Bewegung nie.
            return AnyView(withAnchor.claimsMousePressForFileDrag())
        }

        // ⚠️ UND NUR DORT NICHT, wo schon eine Geste liegt (hier: die
        // Rechnungszeile in der Projektliste ist ein `Button`). Zwei
        // konkurrierende Gesten lassen die Zieh-Ereignisse verschwinden –
        // siehe die ausführliche Regel in `Services/FileDragArea.swift`.
        return AnyView(withAnchor)
    }
}

extension View {
    /// Macht diese Fläche ziehbar: Beim Ziehen entsteht eine PDF-Datei der
    /// Rechnung und geht als Datei an den Empfänger (Mail als Anhang,
    /// Finder als Datei, …).
    ///
    /// - Parameter claimsMousePress: `true` nur auf Flächen, die den
    ///   Mausdruck noch nicht selbst beanspruchen. Auf einem `Button` oder
    ///   einer Fläche mit eigener Geste MUSS `false` stehen (Standard),
    ///   sonst streiten sich zwei Gesten und der Zug fällt aus.
    func invoicePDFDrag(_ invoice: Invoice, claimsMousePress: Bool = false) -> some View {
        modifier(InvoicePDFDragModifier(invoice: invoice, claimsMousePress: claimsMousePress))
    }
}
