import Foundation
import MacCleanKit

public struct LargeOldFilesModule: ScanModule {
    public let id = "large_old_files"
    public var name: String { L10n.tr("大文件与旧文件", "Large & Old Files") }
    public let category = ModuleCategory.files

    // Excluded from Smart Scan's "junk found" total: large media (music,
    // videos, project files) is not junk, and folding it into the headline
    // number is misleading. It stays discoverable in its own dedicated
    // section, which runs its own scan. Mirrors the other `.files` modules
    // (Duplicates, SpaceLens, Shredder), which are opt-in for the same reason.
    public let includedInSmartScan = false

    private let scanner = TargetedScanner()
    private let minSize: UInt64
    private let minAge: TimeInterval?
    private let additionalRoots: [URL]
    private let includeHome: Bool
    private let includeDownloads: Bool

    /// How far back "old" reaches when the caller does not say.
    public static let defaultOldThreshold: TimeInterval = 180 * 24 * 3600

    /// - Parameter minAge: how far back "old" reaches. It *classifies* results
    ///   (see `splitLargeAndOld`) and never filters the walk: a size scan has to
    ///   see files modified recently too, or a fresh 4 GB model file vanishes.
    public init(
        minSize: UInt64 = 50 * 1024 * 1024,
        minAge: TimeInterval? = nil,
        additionalRoots: [URL] = [],
        includeHome: Bool = true,
        includeDownloads: Bool = true
    ) {
        self.minSize = minSize
        self.minAge = minAge
        self.additionalRoots = additionalRoots
        self.includeHome = includeHome
        self.includeDownloads = includeDownloads
    }

    public func scan() async -> [ScanResult] {
        // The walk is size-only. Passing `minAge` to the scanner dropped every
        // file modified inside that window *before* it could be classified as
        // large, so a scan of ~ lost its whole model folder and kept only a few
        // old tool binaries. Age is applied by `splitLargeAndOld` instead.
        let items = await scanner.scan(targets: Self.targets(
            minSize: minSize,
            additionalRoots: additionalRoots,
            includeHome: includeHome,
            includeDownloads: includeDownloads
        ))
        let split = Self.splitLargeAndOld(
            items: items,
            minSize: minSize,
            oldThreshold: minAge ?? Self.defaultOldThreshold
        )

        return Self.makeResults(large: split.large, old: split.old).filteringUncleanable()
    }

    /// One enumerated target per included root. Pure, so a view can explain
    /// exactly what a scan will cover before it starts.
    /// Targets carry no age filter on purpose: they describe *where* a scan
    /// looks. Age filters here would shorten the walk itself (see `scan()`).
    public static func targets(
        minSize: UInt64,
        additionalRoots: [URL] = [],
        includeHome: Bool = true,
        includeDownloads: Bool = true
    ) -> [ScanTarget] {
        var targets: [ScanTarget] = []
        if includeHome {
            // Library is skipped: it is the caches/logs modules' territory and
            // walking it multiplies the scan time for no Large & Old Files win.
            targets.append(ScanTarget(
                path: MCConstants.home,
                recursive: true,
                maxDepth: 5,
                minSize: minSize,
                excludePatterns: ["Library", ".Trash", ".git", "node_modules"]
            ))
        }
        if includeDownloads {
            targets.append(ScanTarget(
                path: MCConstants.downloads,
                recursive: true,
                minSize: minSize
            ))
        }
        // User-picked folders are enumerated at any depth with nothing excluded:
        // they asked for that folder specifically. The scanner de-duplicates
        // anything that also falls under ~ or ~/Downloads.
        targets += additionalRoots.map {
            ScanTarget(path: $0, recursive: true, minSize: minSize)
        }
        return targets
    }

    /// Reads a folder's file count and total size directly (one directory
    /// walk, no size/age filter), so the UI can show what adding it will scan
    /// before any scan runs.
    public static func folderSummary(at root: URL) -> FolderSummary {
        var count = 0
        var total: UInt64 = 0
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        if let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants, .skipsHiddenFiles]
        ) {
            while let url = enumerator.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isDirectory != true else { continue }
                count += 1
                total += UInt64(values.fileSize ?? 0)
            }
        }
        return FolderSummary(fileCount: count, totalSize: total)
    }

    /// Pure result builder for testability. Large and old files always require
    /// explicit user selection before cleaning.
    ///
    /// Returns the results *unfiltered*: callers must apply
    /// `filteringUncleanable()` before showing them (see `scan()`). That step is
    /// deliberately kept out here so this builder stays pure and can be tested
    /// with synthetic items that don't exist on disk.
    internal static func makeResults(large: [FileItem], old: [FileItem]) -> [ScanResult] {
        var results: [ScanResult] = []
        if !large.isEmpty {
            results.append(ScanResult(category: .largeFiles, items: large, autoSelect: false))
        }
        if !old.isEmpty {
            results.append(ScanResult(category: .oldFiles, items: old, autoSelect: false))
        }
        return results
    }

    /// Pure splitter for testability: classifies file items into "large" and "old"
    /// buckets based on size and modification age. Both buckets are sorted
    /// (large: descending size; old: ascending mod date).
    public static func splitLargeAndOld(
        items: [FileItem],
        minSize: UInt64,
        oldThreshold: TimeInterval = LargeOldFilesModule.defaultOldThreshold,
        now: Date = Date()
    ) -> (large: [FileItem], old: [FileItem]) {
        var large: [FileItem] = []
        var old: [FileItem] = []
        let cutoff = now.addingTimeInterval(-oldThreshold)

        for item in items where !item.isDirectory {
            if item.size >= minSize { large.append(item) }
            if let modDate = item.modificationDate, modDate < cutoff { old.append(item) }
        }
        large.sort { $0.size > $1.size }
        old.sort { ($0.modificationDate ?? .distantFuture) < ($1.modificationDate ?? .distantFuture) }

        return (large, old)
    }
}

/// What a folder holds, priced before a scan runs so the UI can say what
/// adding it will cost (top-level, like the module: same target, same tests).
public struct FolderSummary: Sendable, Equatable {
    public let fileCount: Int
    public let totalSize: UInt64

    public init(fileCount: Int, totalSize: UInt64) {
        self.fileCount = fileCount
        self.totalSize = totalSize
    }
}

// `FileGroup` moved to MacCleanKit — see Sources/MacCleanKit/FileGroup.swift.