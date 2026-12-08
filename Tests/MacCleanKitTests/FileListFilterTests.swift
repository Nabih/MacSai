import XCTest
import UniformTypeIdentifiers
@testable import MacCleanKit

final class FileListFilterTests: XCTestCase {
    private func item(
        _ name: String,
        path: String? = nil,
        size: UInt64 = 1_000,
        type: UTType? = nil
    ) -> FileItem {
        FileItem(
            url: URL(filePath: path ?? "/Users/test/\(name)"),
            name: name,
            size: size,
            allocatedSize: size,
            isDirectory: false,
            contentType: type
        )
    }

    // MARK: - Parsing

    func testEmptyOrTooShortQueriesAreInactive() {
        for text in ["", "   ", "m", "\n"] {
            let filter = FileListFilter(text: text)
            XCTAssertTrue(filter.isEmpty, "\"\(text)\" should not filter")
            XCTAssertFalse(filter.isActive)
        }
    }

    func testWhitespaceIsTrimmedButCaseIsKeptForDisplay() {
        let filter = FileListFilter(text: "  MP4  ")
        XCTAssertEqual(filter.text, "MP4")
        XCTAssertTrue(filter.isActive)
    }

    // MARK: - Extension matching

    func testExtensionMatchesCaseInsensitively() {
        let filter = FileListFilter(text: ".mp4")
        XCTAssertTrue(filter.matches(item("clip.MP4")))
        XCTAssertTrue(filter.matches(item("clip.mp4")))
        XCTAssertFalse(filter.matches(item("clip.mov")))
        XCTAssertFalse(filter.matches(item("clip")))
    }

    func testDotPrefixAndGlobFormsMatchTheSameExtension() {
        for text in [".mp4", "*.mp4", ".MP4", "*.MP4;"] {
            XCTAssertTrue(FileListFilter(text: text).matches(item("a.mp4")), text)
        }
    }

    func testExtensionCanBeCombinedWithACommaPipeOrSpace() {
        for text in ["mp4|mov", ".mp4,.mov", ".mp4 .MOV", ".mp4, .MOV"] {
            let filter = FileListFilter(text: text)
            XCTAssertTrue(filter.matches(item("a.mp4")), text)
            XCTAssertTrue(filter.matches(item("a.mov")), text)
            XCTAssertFalse(filter.matches(item("a.png")), text)
        }
    }

    func testFamilyWordsMatchEveryKnownExtension() {
        let video = FileListFilter(text: "video")
        XCTAssertTrue(video.matches(item("a.mp4")))
        XCTAssertTrue(video.matches(item("a.mov")))
        XCTAssertTrue(video.matches(item("a.mkv")))
        XCTAssertFalse(video.matches(item("a.png")))

        let images = FileListFilter(text: "image")
        XCTAssertTrue(images.matches(item("a.heic")))
        XCTAssertTrue(images.matches(item("a.png")))
        XCTAssertFalse(images.matches(item("a.mp4")))

        let audio = FileListFilter(text: "audio")
        XCTAssertTrue(audio.matches(item("a.flac")))
        XCTAssertFalse(audio.matches(item("a.mp4")))
    }

    func testGlobFamilyFormMatchesLikeTheBareWord() {
        let glob = FileListFilter(text: "video/*")
        XCTAssertTrue(glob.matches(item("a.mov")))
        XCTAssertTrue(glob.matches(item("a.mp4")))
        XCTAssertFalse(glob.matches(item("a.png")))
    }

    func testContentTypeCatchesFilesWithUnexpectedExtensions() {
        // A .dat that macOS identifies as a movie should answer a "video" query,
        // the same way Finder does.
        let filter = FileListFilter(text: "video")
        XCTAssertTrue(filter.matches(item("clip.dat", type: .mpeg4Movie)))
        XCTAssertFalse(filter.matches(item("clip.dat", type: .plainText)))
    }

    func testBareWordIsANameSearchEvenWhenItLooksLikeAnExtension() {
        // `mp4` in a query box is ambiguous. Treating every lookalike word as a
        // type broke name searches for real files like `browsers.mov`.
        let filter = FileListFilter(text: "mov")
        XCTAssertTrue(filter.matches(item("browsers.mov")))
        XCTAssertFalse(filter.describesTypes)
    }

    func testTypedExtensionAndWordNarrowTogether() {
        // `.mp4 today` means today's mp4s, not every mp4.
        let filter = FileListFilter(text: ".mp4 today")
        XCTAssertTrue(filter.matches(item("today-clip.mp4")))
        XCTAssertFalse(filter.matches(item("last-year.mp4")))
    }
    // MARK: - Name and path matching

    func testPlainWordMatchesAnywhereInTheName() {
        let filter = FileListFilter(text: "z_im")
        XCTAssertTrue(filter.matches(item("z_image_turbo_1.0_i8x.ckpt")))
        XCTAssertTrue(filter.matches(item("my_z_imaging.txt")))
        XCTAssertFalse(filter.matches(item("photo.jpg")))
    }

    func testNameMatchingIsCaseInsensitive() {
        XCTAssertTrue(FileListFilter(text: "FORECAST").matches(item("forecastalerts.db")))
    }

    func testShortTermsDoNotSearchThePath() {
        // A two-letter term matches half of /Users/... and would keep everything.
        let filter = FileListFilter(text: "ab")
        XCTAssertFalse(filter.matches(item("photo.jpg", path: "/Users/ab/photo.jpg")))
        XCTAssertTrue(filter.matches(item("abcd.jpg")))
    }

    func testLongerTermsSearchThePath() {
        let filter = FileListFilter(text: "comfyui")
        let path = "/Users/test/ComfyUI-Shared/models/x/model.safetensors"
        XCTAssertTrue(filter.matches(item("model.safetensors", path: path)))
    }

    // MARK: - Filtering results

    func testFilteredDropsEmptyCategoriesAndKeepsMetadata() {
        let results = [
            ScanResult(category: .largeFiles, items: [item("a.mp4"), item("b.png")], autoSelect: false),
            ScanResult(category: .oldFiles, items: [item("c.png")], autoSelect: false),
            ScanResult(category: .duplicates, items: [item("d.txt")], autoSelect: true),
        ]
        let filtered = FileListFilter(text: "png").filtered(results)
        XCTAssertEqual(filtered.map(\.category), [.largeFiles, .oldFiles])
        XCTAssertEqual(filtered[0].items.map(\.name), ["b.png"])
        XCTAssertEqual(filtered[1].items.map(\.name), ["c.png"])
        XCTAssertFalse(filtered[0].autoSelect)
    }

    func testInactiveFilterReturnsResultsUnchanged() {
        let results = [ScanResult(category: .largeFiles, items: [item("a.mp4")], autoSelect: false)]
        XCTAssertEqual(FileListFilter.empty.filtered(results).count, 1)
        XCTAssertTrue(FileListFilter(text: "no-such-name").filtered(results).isEmpty)
    }

    func testTypeQueriesDescribeTypes() {
        XCTAssertTrue(FileListFilter(text: ".mp4").describesTypes)
        XCTAssertFalse(FileListFilter(text: "mp4").describesTypes)
        XCTAssertTrue(FileListFilter(text: "video").describesTypes)
        XCTAssertFalse(FileListFilter(text: "invoice").describesTypes)
    }

    func testDuplicateCategoriesKeepEveryMatchingItemOnce() {
        // The same file can be both large and old; the filter must not merge or
        // duplicate rows across categories.
        let file = item("movie.mp4")
        let results = [
            ScanResult(category: .largeFiles, items: [file], autoSelect: false),
            ScanResult(category: .oldFiles, items: [file], autoSelect: false),
        ]
        let filtered = FileListFilter(text: "mp4").filtered(results)
        XCTAssertEqual(filtered.flatMap(\.items).count, 2)
    }
}