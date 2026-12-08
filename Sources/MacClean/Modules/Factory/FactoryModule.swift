import SwiftUI
import MacCleanKit

public struct FactoryModule: ScanModule, Hashable, Sendable {
    public let id = "factory"
    public var name: String { L10n.tr("大文件与旧文件", "Large & Old Files") }
    public let category = ModuleCategory.files

    /// Junk is never the point here: like the other Files modules, Large & Old
    /// Files stays out of the Smart Scan total.
    public let includedInSmartScan = false

    /// Size floor for "large". Lower than the old module's 50 MB default so
    /// the list stays useful on a small drive; adjustable in the view.
    public let minSize: UInt64
    /// Folders the user added to the scan (one per chip).
    public let roots: [URL]

    public init(minSize: UInt64 = 10 * 1024 * 1024, roots: [URL] = []) {
        self.minSize = minSize
        self.roots = roots
    }

    public func scan() async -> [ScanResult] {
        let module = LargeOldFilesModule(minSize: minSize, additionalRoots: roots)
        return await module.scan()
    }

    /// Recursively price the folders the user added. Reads the disk, so run it
    /// off the main thread (see `FactoryView`).
    public static func summarize(_ roots: [URL]) -> [FolderSummary] {
        roots.map { LargeOldFilesModule.folderSummary(at: $0) }
    }
}