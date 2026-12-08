import AppKit
import SwiftUI
import MacCleanKit

/// Large & Old Files: recursive scans of the folders people actually forget
/// about (`~/.local`, an external drive, a photo library), thresholds you can
/// tune, and a type/name filter over the combined result list.
struct FactoryView: View {
    @Environment(AppState.self) private var appState
    @State private var results: [ScanResult] = []
    @State private var selectedItems: Set<URL> = []
    @State private var isScanning = false
    @State private var scanProgress: Double = 0
    @State private var scanPhase = ""
    @State private var scanComplete = false
    @State private var completion: CleanSummary?
    @State private var cleaning: CleaningEngine.Progress?
    @State private var cleanTask: Task<Void, Never>?

    // Scan options. Persisted because they describe what the user calls
    // "large" and "a long time ago", which rarely changes between scans.
    @AppStorage("factory.minSizeMB") private var minSizeMB = 10
    @AppStorage("factory.oldMonths") private var oldMonths = 6
    @AppStorage("factory.includeHome") private var includeHome = true
    @AppStorage("factory.includeDownloads") private var includeDownloads = true
    /// User-added folders, newline separated (`@AppStorage` stores strings).
    @AppStorage("factory.customRoots") private var customRootPaths = ""
    /// File counts for user-added folders, priced off the main thread.
    @State private var summaries: [String: FolderSummary] = [:]

    var body: some View {
        ModuleContainerView(
            title: L10n.tr("大文件与旧文件", "Large & Old Files"),
            subtitle: L10n.tr("按大小和上次修改时间扫描任意文件夹，再按类型或名称筛选",
                              "Scan any folder by size and last-modified date, then filter by type or name"),
            theme: .files,
            emptyMessage: L10n.tr("未找到大文件或旧文件", "No large or old files found"),
            results: results,
            selectedItems: $selectedItems,
            isScanning: isScanning,
            scanProgress: scanProgress,
            scanPhase: scanPhase,
            scanComplete: scanComplete,
            completion: completion,
            cleaning: cleaning,
            onScan: scan,
            onClean: clean,
            onCancelClean: { cleanTask?.cancel() },
            onReset: reset,
            resultsContent: {
                AnyView(
                    // A category's checkbox covers only the rows the filter
                    // currently shows, so a bulk tick can never queue a file
                    // that scrolled out of sight.
                    FileListView(results: results, selectedItems: $selectedItems, showsFilter: true)
                )
            }
        )
        // The scan options stay visible after a scan, so the thresholds can be
        // changed and the scan re-run without leaving the results.
        .safeAreaInset(edge: .top, spacing: 0) {
            if isScanning || (cleaning == nil && completion == nil) {
                optionsBar
            }
        }
        .onAppear {
            if let e = appState.scanResultsStore.entry(for: .largeOldFiles) {
                results = e.results
                selectedItems = e.selection
                scanComplete = e.scanComplete
            }
        }
        .onDisappear {
            appState.scanResultsStore.save(
                results: results,
                selection: selectedItems,
                scanComplete: scanComplete,
                for: .largeOldFiles
            )
        }
        // Price a folder the moment it is added, never on the render path.
        .task(id: rootsKey) {
            let roots = customRoots
            guard !roots.isEmpty else {
                summaries = [:]
                return
            }
            let priced = await Task.detached(priority: .utility) {
                roots.map { ($0.path(percentEncoded: false), LargeOldFilesModule.folderSummary(at: $0)) }
            }.value
            summaries = Dictionary(priced, uniquingKeysWith: { first, _ in first })
        }
    }

    // MARK: - Options

    private var minSizeBytes: UInt64 {
        UInt64(max(minSizeMB, 1)) * 1024 * 1024
    }

    /// `nil` means "any age".
    private var minAge: TimeInterval? {
        oldMonths <= 0 ? nil : TimeInterval(oldMonths) * 30 * 24 * 3600
    }

    private var rootPaths: [String] {
        customRootPaths
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var rootsKey: String { rootPaths.joined(separator: "|") }

    private var customRoots: [URL] {
        rootPaths.map { URL(filePath: Self.expand($0)) }
    }

    private var homePath: String { MCConstants.home.path(percentEncoded: false) }
    private var downloadsPath: String { MCConstants.downloads.path(percentEncoded: false) }

    /// `~/foo` and `$HOME/foo` are easy to type but `URL(filePath:)` would read
    /// them as relative to /.
    static func expand(_ path: String) -> String {
        let home = MCConstants.home.path(percentEncoded: false)
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        if path.hasPrefix("$HOME/") { return home + path.dropFirst(5) }
        return path
    }

    /// Tilde form for display.
    static func display(_ path: String) -> String {
        let home = MCConstants.home.path(percentEncoded: false)
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private var optionsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { optionsChips; Spacer(minLength: 8); thresholdsMenu }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) { optionsChips; Spacer(minLength: 0) }
                HStack(spacing: 6) { Spacer(minLength: 0); thresholdsMenu }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.primary.opacity(0.05))
    }

    private var optionsChips: some View {
        HStack(spacing: 6) {
            scopeChip(L10n.tr("个人目录", "Home"), path: homePath, isOn: $includeHome)
            scopeChip(L10n.tr("下载", "Downloads"), path: downloadsPath, isOn: $includeDownloads)
            ForEach(customRoots, id: \.self) { root in
                customChip(root)
            }
            addFolderButton
        }
        .lineLimit(1)
    }

    private func scopeChip(_ title: String, path: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .font(.caption2)
                    .foregroundStyle(isOn.wrappedValue ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(title)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.primary.opacity(isOn.wrappedValue ? 0.12 : 0.04))
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(path)
    }

    private func customChip(_ root: URL) -> some View {
        let path = root.path(percentEncoded: false)
        let summary = summaries[path]
        return Button {
            customRootPaths = rootPaths.filter { $0 != path }.joined(separator: "\n")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.caption2)
                Text(Self.display(path))
                    .font(.caption)
                Text(summary.map { "\($0.fileCount.formatted()) files" } ?? "…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.primary.opacity(0.12))
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.tr("从扫描中移除", "Remove from scan"))
    }

    private var addFolderButton: some View {
        Button {
            pickFolders()
        } label: {
            Label(L10n.tr("添加位置", "Add a location"), systemImage: "folder.badge.plus")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
    }

    private var thresholdsMenu: some View {
        Menu {
            Text(L10n.tr("大文件超过", "Large means over"))
            Picker(L10n.tr("大文件超过", "Large means over"), selection: $minSizeMB) {
                ForEach([5, 10, 50, 100, 500, 1000], id: \.self) { mb in
                    Text(ByteCountFormatter.string(fromByteCount: Int64(mb) * 1024 * 1024, countStyle: .file))
                        .tag(mb)
                }
            }
            Divider()
            Text(L10n.tr("旧文件修改于", "Old means last modified"))
            Picker(L10n.tr("旧文件修改于", "Old means last modified"), selection: $oldMonths) {
                Text(L10n.tr("不限时间", "Any time")).tag(0)
                Text(L10n.tr("至少 1 个月前", "1+ month ago")).tag(1)
                Text(L10n.tr("至少 3 个月前", "3+ months ago")).tag(3)
                Text(L10n.tr("至少 6 个月前", "6+ months ago")).tag(6)
                Text(L10n.tr("至少 1 年前", "1+ year ago")).tag(12)
                Text(L10n.tr("至少 2 年前", "2+ years ago")).tag(24)
            }
        } label: {
            Label(thresholdLabel, systemImage: "slider.horizontal.3")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(L10n.tr("大小与年龄阈值", "Size and age thresholds"))
    }

    private var thresholdLabel: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(minSizeBytes), countStyle: .file)
        return oldMonths <= 0 ? "> \(size)" : "> \(size) · \(oldMonths)mo"
    }

    /// Native folder picker; multi-select so several locations (an external
    /// drive, a project folder) can be added in one go.
    private func pickFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = L10n.tr("添加", "Add")
        panel.message = L10n.tr("选择要扫描的文件夹", "Choose folders to scan")
        guard panel.runModal() == .OK else { return }
        var merged: [String] = []
        for path in rootPaths + panel.urls.map { $0.path(percentEncoded: false) } where !merged.contains(path) {
            merged.append(path)
        }
        customRootPaths = merged.joined(separator: "\n")
    }
    // MARK: - Scan / clean

    private func scan() {
        isScanning = true
        scanComplete = false
        scanProgress = 0
        results = []
        selectedItems = []
        Task {
            let scanStart = Date()

            scanPhase = L10n.tr("正在扫描所选位置...", "Scanning the selected locations...")
            scanProgress = 0.2

            // A user-picked root that is really a volume root (/Volumes/Drive)
            // must not drag in the whole drive when they meant one folder; the
            // picker only ever hands us folders, so scan them as given.
            let roots = customRoots
            let module = LargeOldFilesModule(
                minSize: minSizeBytes,
                minAge: minAge,
                additionalRoots: roots,
                includeHome: includeHome,
                includeDownloads: includeDownloads
            )

            async let scanTask = module.scan()
            try? await Task.sleep(for: .milliseconds(400))
            scanPhase = L10n.tr("正在检查文件大小与访问日期...", "Checking file sizes and dates...")
            scanProgress = 0.7

            results = await scanTask

            scanPhase = L10n.tr("正在整理结果...", "Grouping results...")
            scanProgress = 0.9

            let elapsed = Date().timeIntervalSince(scanStart)
            if elapsed < 2.0 {
                try? await Task.sleep(for: .milliseconds(Int((2.0 - elapsed) * 1000)))
            }
            scanProgress = 1.0

            isScanning = false
            scanComplete = true
        }
    }

    private func clean() {
        let preCleanSelectedCount = selectedItems.count
        cleaning = CleaningEngine.Progress(
            totalItems: preCleanSelectedCount,
            processedItems: 0, removedSoFar: 0, freedBytesSoFar: 0
        )
        cleanTask = Task {
            let result = await CleanActions.executeUserClean(
                results: results,
                selectedItems: selectedItems,
                engine: appState.cleaningEngine,
                onProgress: { progress in
                    Task { @MainActor in cleaning = progress }
                }
            )
            cleaning = nil
            completion = CleanSummary(
                selectedCount: preCleanSelectedCount,
                removedCount: result.removedCount,
                freedBytes: result.freedBytes,
                errorMessages: result.errors.map(\.error)
            )
        }
    }

    private func reset() {
        results = []
        selectedItems = []
        completion = nil
        cleaning = nil
        cleanTask = nil
        scanComplete = false
    }
}