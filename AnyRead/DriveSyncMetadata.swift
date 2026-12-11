import Foundation

@MainActor
final class DriveSyncMetadata {
    struct DownloadItem: Sendable {
        let url: URL
        let fraction: Double?
        let bytes: Int64?
        let isDownloading: Bool
    }

    private let query = NSMetadataQuery()
    private var started = false

    private func start() -> Bool {
        if !started {
            query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
            query.predicate = NSCompoundPredicate(orPredicateWithSubpredicates:
                ["json", "txt", "epub", "pdf", "md", "rtf"].map {
                    NSPredicate(format: "%K ENDSWITH %@", NSMetadataItemFSNameKey, "." + $0)
                }
            )
            started = query.start()
        }
        return started
    }

    func fileURLs() -> Set<URL> {
        guard start() else { return [] }
        query.disableUpdates()
        defer { query.enableUpdates() }
        return Set(query.results.compactMap { result in
            (result as? NSMetadataItem)?.value(forAttribute: NSMetadataItemURLKey) as? URL
        })
    }

    func downloadItem(for file: URL) -> DownloadItem? {
        guard start() else { return nil }
        let name = file.lastPathComponent
        let path = file.resolvingSymlinksInPath().path
        query.disableUpdates()
        defer { query.enableUpdates() }
        for case let item as NSMetadataItem in query.results {
            guard item.value(forAttribute: NSMetadataItemFSNameKey) as? String == name,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.resolvingSymlinksInPath().path == path else { continue }
            let percent = item.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? NSNumber
            let size = item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber
            let downloading = item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadingKey) as? NSNumber
            return DownloadItem(url: url, fraction: percent.map { $0.doubleValue / 100 },
                                bytes: size.flatMap { $0.int64Value > 0 ? $0.int64Value : nil },
                                isDownloading: downloading?.boolValue == true)
        }
        return nil
    }
}
