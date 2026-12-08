import XCTest
import Foundation
@testable import MacClean
@testable import MacCleanKit

final class LargeOldFilesSplitterTests: XCTestCase {

    private func makeFile(_ name: String, size: UInt64, mod: Date? = nil) -> FileItem {
        FileItem(
            url: URL(filePath: "/\(name)"),
            name: name, size: size, allocatedSize: size,
            isDirectory: false, modificationDate: mod
        )
    }

    private func makeFile(at path: String, size: UInt64, mod: Date? = nil) -> FileItem {
        FileItem(
            url: URL(filePath: path),
            name: URL(filePath: path).lastPathComponent,
            size: size, allocatedSize: size,
            isDirectory: false, modificationDate: mod
        )
    }

    func testSplitLargeAndOld_classifies() {
        let now = Date()
        let yearOld = now.addingTimeInterval(-365 * 24 * 3600)
        let recent = now.addingTimeInterval(-10 * 24 * 3600)

        let items = [
            makeFile("big-recent", size: 100 * 1024 * 1024, mod: recent),
            makeFile("small-old", size: 1024, mod: yearOld),
            makeFile("big-old", size: 200 * 1024 * 1024, mod: yearOld),
        ]
        let split = LargeOldFilesModule.splitLargeAndOld(items: items, minSize: 50 * 1024 * 1024, now: now)
        // Large = anything ≥ 50 MB → big-recent + big-old
        XCTAssertEqual(split.large.count, 2)
        // Old = > 180 days → small-old + big-old (small-old by date only)
        XCTAssertEqual(split.old.count, 2)
    }

    func testSplitSortsLargeBySize() {
        let items = [
            makeFile("a", size: 100 * 1024 * 1024),
            makeFile("b", size: 500 * 1024 * 1024),
            makeFile("c", size: 200 * 1024 * 1024),
        ]
        let split = LargeOldFilesModule.splitLargeAndOld(items: items, minSize: 50 * 1024 * 1024)
        XCTAssertEqual(split.large.map(\.name), ["b", "c", "a"])
    }

    func testSplitIgnoresDirectories() {
        let dir = FileItem(
            url: URL(filePath: "/folder"), name: "folder", size: 1_000_000_000,
            allocatedSize: 1_000_000_000, isDirectory: true
        )
        let split = LargeOldFilesModule.splitLargeAndOld(items: [dir], minSize: 1024)
        XCTAssertTrue(split.large.isEmpty)
        XCTAssertTrue(split.old.isEmpty)
    }

    func testSplitNoModDateNotIncludedInOld() {
        let items = [makeFile("undated", size: 100 * 1024 * 1024, mod: nil)]
        let split = LargeOldFilesModule.splitLargeAndOld(items: items, minSize: 50 * 1024 * 1024)
        XCTAssertEqual(split.large.count, 1)
        XCTAssertEqual(split.old.count, 0)
    }

    func testMakeResultsPreservesBucketsWithoutAutoSelection() {
        let documents = makeFile(at: "/Users/test/Documents/archive.mov", size: 200)
        let desktop = makeFile(at: "/Users/test/Desktop/notes.txt", size: 20)
        let pictures = makeFile(at: "/Users/test/Pictures/photo.raw", size: 100)

        let results = LargeOldFilesModule.makeResults(
            large: [documents, pictures],
            old: [desktop, pictures]
        )

        XCTAssertEqual(results.map(\.category), [.largeFiles, .oldFiles])
        XCTAssertEqual(results.map(\.items), [[documents, pictures], [desktop, pictures]])
        XCTAssertEqual(results.map(\.autoSelect), [false, false])
        XCTAssertTrue(LargeOldFilesModule.makeResults(large: [], old: []).isEmpty)
        XCTAssertEqual(
            LargeOldFilesModule.makeResults(large: [documents], old: []).map(\.category),
            [.largeFiles]
        )
        XCTAssertEqual(
            LargeOldFilesModule.makeResults(large: [], old: [desktop]).map(\.category),
            [.oldFiles]
        )
    }

    // Local fork: the view can tick Home and Downloads off and add its own
    // folders, so the target list is now built from options instead of being
    // fixed. These cases pin down what a scan covers.
    func testTargetsCoverHomeAndDownloadsByDefault() {
        let targets = LargeOldFilesModule.targets(minSize: 1)
        XCTAssertEqual(
            targets.map { $0.path.path(percentEncoded: false) },
            [
                MCConstants.home.path(percentEncoded: false),
                MCConstants.downloads.path(percentEncoded: false),
            ]
        )
        XCTAssertTrue(targets.allSatisfy(\.recursive))
        XCTAssertTrue(targets.allSatisfy { $0.minAge == nil })
    }

    func testTargetsRespectTheScopeToggles() {
        let downloadsOnly = LargeOldFilesModule.targets(
            minSize: 1, includeHome: false, includeDownloads: true
        )
        XCTAssertEqual(downloadsOnly.count, 1)
        XCTAssertEqual(downloadsOnly[0].path, MCConstants.downloads)

        XCTAssertTrue(LargeOldFilesModule.targets(minSize: 1, includeHome: false, includeDownloads: false).isEmpty)
    }

    func testTargetsAppendUserPickedFoldersWithNoExclusions() {
        let picked = URL(filePath: "/Volumes/Backup/Photos")
        let targets = LargeOldFilesModule.targets(
            minSize: 5,
            additionalRoots: [picked],
            includeHome: false,
            includeDownloads: false
        )
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets[0].path, picked)
        XCTAssertTrue(targets[0].recursive)
        XCTAssertNil(targets[0].maxDepth)
        XCTAssertEqual(targets[0].excludePatterns, [])
        XCTAssertEqual(targets[0].minSize, 5)
    }

    /// Regression: the walk is size-only. A target that carried the "old" age
    /// filter dropped every recently modified file before it could be listed as
    /// large, which shrank a home scan from hundreds of GB to a few files.
    func testTargetsNeverCarryTheOldThresholdIntoTheWalk() {
        let targets = LargeOldFilesModule.targets(
            minSize: 10 * 1024 * 1024,
            additionalRoots: [URL(filePath: "/Volumes/Backup/Photos")]
        )
        XCTAssertFalse(targets.isEmpty)
        XCTAssertTrue(
            targets.allSatisfy { $0.minAge == nil },
            "Age classifies results; filtering the walk by it hides recent large files"
        )
    }

    func testRecentLargeFileSurvivesASixMonthOldThreshold() {
        let now = Date()
        let recent = now.addingTimeInterval(-2 * 24 * 3600)
        let items = [makeFile("model.safetensors", size: 4 * 1024 * 1024 * 1024, mod: recent)]

        let split = LargeOldFilesModule.splitLargeAndOld(
            items: items,
            minSize: 10 * 1024 * 1024,
            oldThreshold: 6 * 30 * 24 * 3600,
            now: now
        )

        XCTAssertEqual(split.large.map(\.name), ["model.safetensors"])
        XCTAssertTrue(split.old.isEmpty)
    }

    func testFolderSummaryCountsFilesOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = dir.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(repeating: 0, count: 1_000).write(to: dir.appendingPathComponent("a.bin"))
        try Data(repeating: 0, count: 500).write(to: nested.appendingPathComponent("b.bin"))

        let summary = LargeOldFilesModule.folderSummary(at: dir)
        XCTAssertEqual(summary.fileCount, 2)
        XCTAssertEqual(summary.totalSize, 1_500)
    }
}
