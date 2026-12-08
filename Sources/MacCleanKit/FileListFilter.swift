import Foundation
import UniformTypeIdentifiers

/// What the user typed into a scan-results filter box, parsed into a query the
/// list can match file names, paths and types against.
///
/// The parsing is deliberately forgiving, because nobody reads a manual for a
/// search box:
/// - `.mp4`, `*.mp4`, `mp4|mov`, `.jpg, .png` match those extensions,
/// - `video/*`, `video`, `image`, `audio`, `archive` match a whole family,
/// - `z_im` or `invoice` match anywhere in the file name (and in the path for
///   terms of 3+ letters), so `mp4` alone also finds `movie.mp4`,
/// - everything is case-insensitive.
///
/// A query that names types only type-matches; any free word is a name search.
/// Pure and I/O-free (no disk access, no globals), so the view can hand it
/// typed text and `FileItem`s and a test can assert on the result.
public struct FileListFilter: Equatable, Sendable {
    /// The query exactly as the user typed it (trimmed), for the empty state.
    public let text: String
    private let pattern: Pattern?

    private enum Pattern: Equatable, Sendable {
        /// Case-insensitive substring, searched in the name (and path).
        case text(String, searchPath: Bool)
        /// Lowercased extensions, plus the file families the query named (a
        /// `video` query also picks up `.mov`, `.mkv`, ... via content type).
        case types(extensions: Set<String>, families: Set<Family>, requiring: String?)
    }

    public enum Family: String, Sendable, CaseIterable {
        case video, image, audio, document, archive

        /// Extensions accepted for this family, including the ones a default
        /// macOS install ships (`.mov`, `.heic`, `.m4a`, ...).
        public var extensions: Set<String> {
            switch self {
            case .video: ["mp4", "m4v", "mov", "avi", "mkv", "webm", "wmv", "flv", "mpg", "mpeg", "mts", "m2ts", "3gp", "ogv"]
            case .image: ["jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "tif", "bmp", "webp", "svg", "raw", "dng", "cr2", "nef", "arw"]
            case .audio: ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus", "wma", "caf"]
            case .document: ["pdf", "doc", "docx", "pages", "txt", "rtf", "md", "xls", "xlsx", "numbers", "ppt", "pptx", "key", "csv", "epub"]
            case .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso", "zst"]
            }
        }

        /// Family words a user may type, including a few near-synonyms.
        static func named(_ word: String) -> Family? {
            switch word {
            case "video", "videos", "movie", "movies", "video/*": .video
            case "image", "images", "img", "img/*", "picture", "pictures", "photo", "photos", "image/*": .image
            case "audio", "sound", "sounds", "music", "audio/*": .audio
            case "document", "documents", "doc", "docs", "document/*": .document
            case "archive", "archives", "arch", "archive/*": .archive
            default: nil
            }
        }

        /// The `UTType` a content type must conform to for this family.
        var contentType: UTType? {
            switch self {
            case .video: .movie
            case .image: .image
            case .audio: .audio
            case .document, .archive: nil
            }
        }
    }

    public static let empty = FileListFilter(parsed: "", pattern: nil)

    /// A lone letter matches nearly every file and would make the list flicker
    /// on the first keystroke; wait for a second one.
    static let minimumTextLength = 2

    public init(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self = FileListFilter(parsed: trimmed, pattern: Self.parse(trimmed))
    }

    private init(parsed: String, pattern: Pattern?) {
        self.text = parsed
        self.pattern = pattern
    }

    /// True when there is nothing to filter on, so callers can skip the work.
    public var isEmpty: Bool { pattern == nil }

    public var isActive: Bool { !isEmpty }

    /// True when the query names file types rather than free text, so the empty
    /// state can say "No .mp4 files" instead of "No matches".
    public var describesTypes: Bool {
        if case .types = pattern { return true }
        return false
    }

    /// Whether one item survives the query.
    public func matches(_ item: FileItem) -> Bool {
        switch pattern {
        case nil:
            return true
        case .text(let term, let searchPath):
            if item.name.range(of: term, options: .caseInsensitive) != nil { return true }
            guard searchPath else { return false }
            return item.url.path(percentEncoded: false).range(of: term, options: .caseInsensitive) != nil
        case .types(let extensions, let families, let requiring):
            if let requiring {
                let inName = item.name.range(of: requiring, options: .caseInsensitive) != nil
                let inPath = requiring.count >= 3
                    && item.url.path(percentEncoded: false).range(of: requiring, options: .caseInsensitive) != nil
                if !inName && !inPath { return false }
            }
            let ext = item.fileExtension
            if !ext.isEmpty && extensions.contains(ext) { return true }
            let type = item.contentType
            for family in families {
                if !ext.isEmpty && family.extensions.contains(ext) { return true }
                if let type, let target = family.contentType, type.conforms(to: target) { return true }
            }
            return false
        }
    }

    /// Apply the query to every category, dropping categories that keep
    /// nothing so a header never sits above an empty list.
    ///
    /// Like `FileListSort.sorted`, call this once when the query changes (off
    /// the main thread for large result sets), not on every render.
    public func filtered(_ results: [ScanResult]) -> [ScanResult] {
        guard pattern != nil else { return results }
        return results.compactMap { result in
            let items = result.items.filter(matches)
            guard !items.isEmpty else { return nil }
            return ScanResult(category: result.category, items: items, autoSelect: result.autoSelect)
        }
    }

    // MARK: - Parsing

    /// Split on spaces and commas (`|` stays inside a chunk, so `mp4|mov`
    /// stays one term), then group every term into extensions or free text.
    /// Terms that look like types win: `mp4 report` is still a type query,
    /// because that is what the user most likely meant.
    private static func parse(_ text: String) -> Pattern? {
        guard text.count >= minimumTextLength else { return nil }

        let terms = text
            .split { $0 == " " || $0 == "," || $0 == "\t" }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }

        var extensions = Set<String>()
        var families = Set<Family>()
        var words: [String] = []
        var typesWereTyped = false

        for term in terms {
            switch classify(term) {
            case .extensions(let found):
                typesWereTyped = true
                extensions.formUnion(found)
            case .family(let family):
                typesWereTyped = true
                families.insert(family)
                extensions.formUnion(family.extensions)
            case .word:
                words.append(term)
            }
        }

        if typesWereTyped {
            // Any leftover word narrows the types (`mp4 today` = today's mp4s)
            // instead of being silently dropped.
            return .types(extensions: extensions, families: families, requiring: words.first)
        }
        guard let word = words.first else { return nil }
        // Paths are only searched for 3+ letters: a two-letter term matches
        // half of /Users/nabih and stops being useful.
        return .text(word, searchPath: word.count >= 3)
    }

    private enum TermKind {
        case extensions(Set<String>)
        case family(Family)
        case word
    }

    /// Only an explicitly typed extension is a type: `.mp4`, `*.mp4`, `*.mp4;`,
    /// `mp4|mov`. A bare word is always a name search, because words that
    /// happen to look like extensions (`config`, `log`, `data`) are far more
    /// common inside file names than as things users type to filter by type.
    /// Family words (`video`, `image/*`) remain the shortcut for whole families.
    private static func classify(_ term: String) -> TermKind {
        var word = term
        word = word.replacingOccurrences(of: "*", with: "")
        let hadDot = word.hasPrefix(".")
        if hadDot { word.removeFirst() }
        // `*.mp4;` -> `mp4`, so a shell-ish glob parses like `.mp4` does.
        if hadDot { word = word.trimmingCharacters(in: CharacterSet(charactersIn: ";")) }
        if word.hasSuffix("/") { word.append("*") }
        word = word.lowercased()

        if let family = Family.named(word) { return .family(family) }

        // A dot or a pipe means the user is naming types explicitly.
        if hadDot || word.contains("|") {
            let found = Set(
                word
                    .split(separator: "|")
                    .map(String.init)
                    .filter { Self.looksLikeExtension($0) }
            )
            if !found.isEmpty { return .extensions(found) }
        }
        return .word
    }

    /// Lowercase letters, digits and `+` (`.c++`), up to 12 characters, with a
    /// trailing `;` allowed so a shell-ish glob (`*.mp4;`) still parses.
    private static func looksLikeExtension(_ word: String) -> Bool {
        var candidate = word
        while let last = candidate.last, last == ";" { candidate.removeLast() }
        guard !candidate.isEmpty, candidate.count <= 12 else { return false }
        return candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+") }
    }
}
