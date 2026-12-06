import Foundation

/// Derived list data survives selection, hover, drag feedback and tab changes.
/// Only a library revision rebuilds file kinds/counts; query changes reuse sorting.
@MainActor
final class MediaAssetListCache {
    final class Snapshot {
        let files: [MediaFile]
        let kindCounts: [MediaFileKind: Int]
        let categoryCounts: [MediaCategory: Int]

        init(files: [MediaFile], kindCounts: [MediaFileKind: Int], categoryCounts: [MediaCategory: Int]) {
            self.files = files
            self.kindCounts = kindCounts
            self.categoryCounts = categoryCounts
        }
    }

    private struct Query: Equatable {
        let text: String
        let kind: MediaFileKind?
        let category: MediaCategory?
        let sort: MediaSortOrder
    }

    private var revision: UInt64?
    private var locale = ""
    private var files: [MediaFile] = []
    private var kinds: [MediaFileKind] = []
    private var kindCounts: [MediaFileKind: Int] = [:]
    private var categoryCounts: [MediaCategory: Int] = [:]
    private var orders: [MediaSortOrder: [Int]] = [:]
    private var lastQuery: Query?
    private var lastSnapshot: Snapshot?
    private(set) var indexBuildCount = 0
    private(set) var sortBuildCount = 0
    private(set) var filterBuildCount = 0

    func snapshot(files: [MediaFile], revision: UInt64, search: String,
                  kind: MediaFileKind?, category: MediaCategory?, sort: MediaSortOrder) -> Snapshot {
        if self.revision != revision || locale != Locale.current.identifier {
            self.revision = revision
            locale = Locale.current.identifier
            self.files = files
            kinds = []
            kinds.reserveCapacity(files.count)
            kindCounts = [:]
            categoryCounts = [:]
            var extensions: [String: MediaFileKind] = [:]
            for file in files {
                let ext = (file.fileName as NSString).pathExtension.lowercased()
                let kind = extensions[ext] ?? MediaFileKind.from(fileName: file.fileName)
                extensions[ext] = kind
                kinds.append(kind)
                kindCounts[kind, default: 0] += 1
                categoryCounts[file.category, default: 0] += 1
            }
            orders = [:]
            lastQuery = nil
            lastSnapshot = nil
            indexBuildCount += 1
        }
        let query = Query(text: search.trimmingCharacters(in: .whitespacesAndNewlines),
                          kind: kind, category: category, sort: sort)
        if query == lastQuery, let lastSnapshot { return lastSnapshot }
        let order: [Int]
        if let cached = orders[sort] {
            order = cached
        } else {
            order = files.indices.sorted { precedes($0, $1, sort: sort) }
            orders[sort] = order
            sortBuildCount += 1
        }
        let visible = order.compactMap { offset -> MediaFile? in
            let file = files[offset]
            if let kind, kinds[offset] != kind { return nil }
            if let category, file.category != category { return nil }
            guard query.text.isEmpty || Self.matches(file, text: query.text) else { return nil }
            return file
        }
        let result = Snapshot(files: visible, kindCounts: kindCounts, categoryCounts: categoryCounts)
        lastQuery = query
        lastSnapshot = result
        filterBuildCount += 1
        return result
    }

    static func matches(_ file: MediaFile, text: String) -> Bool {
        file.title.localizedCaseInsensitiveContains(text)
            || file.fileName.localizedCaseInsensitiveContains(text)
            || file.category.title.localizedCaseInsensitiveContains(text)
    }

    private func precedes(_ lhs: Int, _ rhs: Int, sort: MediaSortOrder) -> Bool {
        let a = files[lhs], b = files[rhs]
        switch sort {
        case .newest:
            return a.dateAdded > b.dateAdded
        case .oldest:
            return a.dateAdded < b.dateAdded
        case .name:
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        case .kind:
            if kinds[lhs] != kinds[rhs] { return kinds[lhs].rawValue < kinds[rhs].rawValue }
            return a.dateAdded > b.dateAdded
        case .category:
            if a.category != b.category { return a.category.sortIndex < b.category.sortIndex }
            return a.dateAdded > b.dateAdded
        }
    }
}
