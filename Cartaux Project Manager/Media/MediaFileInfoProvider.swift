import Foundation
import SwiftUI
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - Dateiart

/// NEU (Medien-Überarbeitung): Grobe Art einer Datei im "Medien"-Tab.
///
/// Die Einteilung richtet sich nach dem UTType der Dateiendung (nicht nach
/// einer fest verdrahteten Liste von Endungen) – dadurch ordnet das System
/// selbst ein, was ein Video ist, und neue Formate funktionieren ohne
/// Codeänderung.
///
/// Dient zwei Zwecken: dem Typ-Filter im Kopf des Medien-Tabs und der
/// Entscheidung, ob eine Kachel ein Standbild oder ein scrub-bares Video
/// zeigt.
nonisolated enum MediaFileKind: String, CaseIterable, Identifiable, Hashable {
    case video
    case image
    case audio
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .video: return "Videos"
        case .image: return "Bilder"
        case .audio: return "Audio"
        case .other: return "Sonstiges"
        }
    }

    var symbolName: String {
        switch self {
        case .video: return "film"
        case .image: return "photo"
        case .audio: return "music.note"
        case .other: return "doc"
        }
    }

    /// Ordnet einen Dateinamen ein. Ordner gibt es in diesem Tab nicht –
    /// `MediaFile` kennt ausschließlich einzelne Dateien.
    static func from(fileName: String) -> MediaFileKind {
        let fileExtension = (fileName as NSString).pathExtension
        guard !fileExtension.isEmpty,
              let type = UTType(filenameExtension: fileExtension) else {
            return .other
        }

        // Reihenfolge ist wichtig: Eine .mov-Datei kann sowohl "movie" als
        // auch "audiovisualContent" sein – Video gewinnt deshalb zuerst.
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        return .other
    }
}

// MARK: - Datei-Informationen

/// NEU (Medien-Überarbeitung): Leichte Zusatzinformationen zu einer
/// Medien-Datei – Dateigröße, und bei Videos zusätzlich Dauer und Auflösung.
///
/// WARUM EIN EIGENER, SCHLANKER ANBIETER: Für die Kacheln werden nur diese
/// drei Werte gebraucht. Der aus dem Info-Panel bekannte
/// `MediaMetadataService` liest dagegen den GANZEN Steckbrief (Codec,
/// Farbraum, GOP-Länge, Timecode …) – für ein Raster mit dutzenden Kacheln
/// wäre das um Größenordnungen zu teuer. Hier wird ausschließlich gelesen,
/// was auch angezeigt wird.
///
/// Alles läuft asynchron und wird im Speicher zwischengespeichert: Ein
/// einmal gelesener Wert wird beim Scrollen nicht erneut von der Platte
/// geholt.
actor MediaFileInfoProvider {

    static let shared = MediaFileInfoProvider()

    init() {}

    nonisolated struct Info: Sendable, Hashable {
        var byteSize: Int64?
        var duration: TimeInterval?
        var pixelSize: CGSize?
    }

    private var cache: [String: Info] = [:]
    /// Reihenfolge des Einfügens – für die einfache Verdrängung unten.
    private var insertionOrder: [String] = []
    private let work = CoalescingWorkPool<String, Info>(limit: 3)

    /// Obergrenze des Zwischenspeichers. Die Werte sind winzig (drei Zahlen)
    /// – die Grenze dient nur dazu, dass er bei zehntausenden Dateien nicht
    /// unbegrenzt wächst.
    private let cacheLimit = 2000

    func info(for url: URL, kind: MediaFileKind) async -> Info {
        let key = "\(url.absoluteString)|\(kind.rawValue)"
        return (try? await work.value(for: key) {
            await self.loadAndCache(url: url, kind: kind)
        }) ?? Info()
    }

    private func loadAndCache(url: URL, kind: MediaFileKind) async -> Info {
        let root = await MainActor.run { BookmarkService.shared.mediaFolderURL }
        let access = root?.startAccessingSecurityScopedResource() ?? false
        defer { if access { root?.stopAccessingSecurityScopedResource() } }
        guard !Task.isCancelled else { return Info() }
        let attributes = await BlockingWork.run { () -> (Int64, Double)? in
            var freshURL = url
            freshURL.removeAllCachedResourceValues()
            guard let values = try? freshURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize else { return nil }
            return (Int64(size), values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        guard let (bytes, modified) = attributes, !Task.isCancelled else { return Info() }
        let key = "\(url.absoluteString)|\(kind.rawValue)|\(bytes)|\(modified)"
        if let cached = cache[key] { return cached }
        let result = await Self.load(url: url, kind: kind, base: Info(byteSize: bytes))
        guard !Task.isCancelled else { return Info() }
        store(result, for: key)
        return result
    }

    private func store(_ info: Info, for key: String) {
        if cache[key] == nil { insertionOrder.append(key) }
        cache[key] = info

        // Einfache Verdrängung: die ältere Hälfte wegwerfen, wenn die
        // Grenze überschritten ist. Für einen reinen Anzeige-Cache reicht
        // das völlig – die Werte lassen sich jederzeit neu lesen.
        if insertionOrder.count > cacheLimit {
            let dropCount = insertionOrder.count / 2
            for droppedKey in insertionOrder.prefix(dropCount) {
                cache.removeValue(forKey: droppedKey)
            }
            insertionOrder.removeFirst(dropCount)
        }
    }

    private nonisolated static func load(url: URL, kind: MediaFileKind, base: Info) async -> Info {
        guard !Task.isCancelled else { return base }
        switch kind {
        case .video, .audio:
            let asset = AVURLAsset(url: url)
            return await withTaskCancellationHandler {
                var info = base
                guard !Task.isCancelled else { return info }
                if let duration = try? await asset.load(.duration), duration.isNumeric {
                    info.duration = duration.seconds
                }
                guard !Task.isCancelled else { return info }
                if kind == .video,
                   let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let naturalSize = try? await track.load(.naturalSize) {
                    info.pixelSize = CGSize(width: abs(naturalSize.width), height: abs(naturalSize.height))
                }
                return info
            } onCancel: {
                asset.cancelLoading()
            }
        case .image:
            return await BlockingWork.run {
                var info = base
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                if let source = CGImageSourceCreateWithURL(url as CFURL, options),
                   let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
                   let width = properties[kCGImagePropertyPixelWidth] as? Int,
                   let height = properties[kCGImagePropertyPixelHeight] as? Int {
                    info.pixelSize = CGSize(width: width, height: height)
                }
                return info
            }
        case .other:
            return base
        }
    }

}

// MARK: - Darstellungs-Helfer

extension MediaFileKind {
    /// Farbe der Art – bewusst unterschiedlich, damit der Typ-Filter und
    /// die Kachel-Badges auf einen Blick lesbar sind.
    var accentColor: Color {
        switch self {
        case .video: return .purple
        case .image: return .blue
        case .audio: return .teal
        case .other: return .secondary
        }
    }
}

extension MediaFileInfoProvider.Info {
    /// "1,2 GB" / "340 MB" / "12 KB" – für das Badge auf der Kachel.
    var formattedSize: String? {
        guard let byteSize, byteSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
    }

    /// "1:42" bzw. "1:02:15" – dieselbe Schreibweise wie bei den
    /// Audiotracks im Musik-Tab.
    var formattedDuration: String? {
        guard let duration, duration > 0, duration.isFinite else { return nil }
        return Self.durationFormatter.string(from: duration)
    }

    /// "1920 × 1080" – führende Nullen und exotische Werte werden
    /// weggelassen, weil sie auf einer Kachel nur Ballast wären.
    var formattedResolution: String? {
        guard let pixelSize, pixelSize.width >= 1, pixelSize.height >= 1 else { return nil }
        return "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = .pad
        // Unter einer Stunde ohne führende "0:" anschreiben ("1:42").
        formatter.collapsesLargestUnit = true
        return formatter
    }()
}
