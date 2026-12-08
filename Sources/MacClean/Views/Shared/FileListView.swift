import SwiftUI
import AppKit
import MacCleanKit

func fileListResultsSignature(sort: FileListSort, results: [ScanResult]) -> String {
    sort.rawValue + "#" + results.map {
        let generation = $0.items.first?.id.uuidString ?? "empty"
        return "\($0.category.rawValue):\($0.items.count):\(generation)"
    }
        .joined(separator: ",")
}

/// Scan-results list: a filter + sort control over an AppKit-backed table.
///
/// The table is `NSTableView` (see `FileTableView`) because SwiftUI's `List`
/// re-diffs every row on each view update, which froze the UI once scans
/// produced tens of thousands of items. Filtering and sorting run off the main
/// thread into `displayResults`; the render path never filters or sorts.
public struct FileListView: View {
    let results: [ScanResult]
    let showsBulkSelection: Bool
    @Binding var selectedItems: Set<URL>
    /// Shows the search field. Callers that delete only what is checked can
    /// leave it off: a filtered-out row would look selected-but-invisible.
    let showsFilter: Bool
    /// The query to apply to `displayResults`, kept across a rescan so the
    /// fresh results are filtered again. The parsed `FileListFilter` itself is
    /// built inside the `.task` below: nothing on the render path filters.
    @State private var filterText = ""
    @State private var expansion = FileListExpansion()
    @State private var sort: FileListSort = .default
    /// Bundle ids of apps running right now, so item rows can show an "App open"
    /// badge. Snapshotted on appear; the set rarely changes during a review.
    @State private var runningBundleIDs: Set<String> = []
    /// Item URLs whose owning app is running. Precomputed off the render path
    /// (the path→bundle-id work is expensive) so selection toggles stay snappy.
    @State private var appRunningURLs: Set<URL> = []
    /// Results with each category's items already filtered and sorted, computed
    /// off-main in the `.task` below. Seeded unsorted so content shows
    /// immediately.
    @State private var displayResults: [ScanResult]
    /// Memoized flattened rows. Rebuilt only when `rowsKey` changes, NOT on
    /// every body evaluation: ContentView keeps this view alive and re-renders
    /// it on every sidebar switch, and re-flattening tens of thousands of rows
    /// each time (plus the table's O(n) diff) caused a multi-second stall when
    /// switching away from a finished junk scan and back.
    @State private var rows: [FileListRow] = []

    public init(
        results: [ScanResult],
        selectedItems: Binding<Set<URL>>,
        showsBulkSelection: Bool = false,
        showsFilter: Bool = false
    ) {
        self.results = results
        self.showsBulkSelection = showsBulkSelection
        self.showsFilter = showsFilter
        self._selectedItems = selectedItems
        self._displayResults = State(initialValue: results)
    }

    public var body: some View {
        VStack(spacing: 0) {
            sortBar

            if showsFilter && typedFilter.isActive && matchedItems.isEmpty {
                noMatchesView
            } else {
                FileTableView(
                    rows: rows,
                    onToggleItem: { toggle($0) },
                    onToggleAll: { toggleAll($0) },
                    onToggleExpand: { expansion.toggle($0) }
                )
            }
        }
        .onAppear {
            runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        }
        // Rebuild the flattened rows only when something they depend on actually
        // changes (displayed result generation, selection, expansion, running
        // apps). A
        // sidebar switch changes none of these, so it does no work here.
        .onChange(of: rowsKey, initial: true) { _, _ in
            rows = FileListRows.flatten(
                results: displayResults,
                isExpanded: { expansion.isExpanded($0) },
                selectedItems: selectedItems,
                appRunningURLs: appRunningURLs,
                hiddenSelection: hiddenSelection
            )
        }
        .onChange(of: selectedItems) { _, _ in
            rows = FileListRows.flatten(
                results: displayResults,
                isExpanded: { expansion.isExpanded($0) },
                selectedItems: selectedItems,
                appRunningURLs: appRunningURLs,
                hiddenSelection: hiddenSelection
            )
        }
        // Recompute "app open" URLs only when the results or running apps change,
        // off the main thread — never on a selection toggle.
        .task(id: "\(sortSignature)#\(runningBundleIDs.count)") {
            let snapshot = results
            let running = runningBundleIDs
            appRunningURLs = await Task.detached(priority: .utility) {
                AppCacheOwnership.runningOwnedURLs(in: snapshot, runningBundleIDs: running)
            }.value
        }
        // Filter and re-sort off the main thread whenever the query, the sort or
        // the result set changes. Keyed on a cheap per-category generation
        // signature so same-count rescans refresh without re-processing on
        // selection toggles.
        .task(id: querySignature) {
            let snapshot = results
            let order = sort
            let query = FileListFilter(text: filterText)
            let processed = await Task.detached(priority: .userInitiated) {
                order.sorted(query.filtered(snapshot))
            }.value
            displayResults = processed
        }
    }

    /// Cheap key for `.task(id:)`: the sort plus each category's count and the
    /// first item's scan-unique identity. A rescan constructs fresh FileItems,
    /// so same-count result sets still start new sorting and ownership tasks.
    /// Computed per render but only O(number of categories).
    private var sortSignature: String {
        fileListResultsSignature(sort: sort, results: results)
    }

    /// The typed query plus the scan generation: a rescan starts a fresh task
    /// that re-applies the current query to the new items.
    private var querySignature: String {
        filterText + "//" + sortSignature
    }

    /// Use the asynchronously processed results here, not the incoming results.
    /// This guarantees the row rebuild happens after `displayResults` receives
    /// the new scan generation.
    private var displayedResultsSignature: String {
        fileListResultsSignature(sort: sort, results: displayResults)
    }

    /// Selection is observed separately: bulk actions can replace the URLs
    /// without changing their count. This key covers the displayed rows only.
    private var rowsKey: String {
        "\(displayedResultsSignature)|exp:\(expansion.signature)|run:\(appRunningURLs.count)"
    }

    private var allItems: [FileItem] {
        results.flatMap(\.items)
    }

    private var matchedItems: [FileItem] {
        displayResults.flatMap(\.items)
    }

    /// The typed query, parsed for display (readout, empty state). The filtered
    /// rows themselves come from the `.task`; this only describes them.
    private var typedFilter: FileListFilter {
        FileListFilter(text: filterText)
    }

    /// Compact filter + sort control above the list. Defaults to largest-first;
    /// lets the user flip to smallest-first or name order.
    private var sortBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                if showsBulkSelection { selectionControls }
                Spacer(minLength: 8)
                if showsFilter && !allItems.isEmpty { filterField }
                sortControl
            }
            VStack(alignment: .leading, spacing: 8) {
                if showsBulkSelection { selectionControls }
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    if showsFilter && !allItems.isEmpty { filterField }
                    sortControl
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Matches names, paths and types (see `FileListFilter`). The count next to
    /// the field compares against the unfiltered total, so "3 / 812" reads as
    /// "your query kept 3 of the 812 files".
    private var filterField: some View {
        FileListFilterBar(
            theme: .files,
            text: $filterText,
            matchCount: typedFilter.isActive ? matchedItems.count : nil,
            totalCount: allItems.count
        )
        .frame(minWidth: 180, idealWidth: 260, maxWidth: 340)
    }

    /// The results a bulk tick covers: only the rows the query keeps when one
    /// is active, so ticking a category can never queue a file the filter
    /// hides. Computed from `results` rather than `displayResults` because the
    /// latter lags a frame behind typing, and a stale unfiltered list here is
    /// exactly what used to select everything.
    private var selectableResults: [ScanResult] {
        typedFilter.isActive ? typedFilter.filtered(results) : results
    }

    /// Selected files per category that the query keeps off screen. They stay
    /// queued for cleaning even though they cannot be seen, so each category
    /// header reports its own count and size (see `HiddenSelection`).
    private var hiddenSelection: [ScanCategory: HiddenSelection] {
        let visibleURLs = Set(displayResults.flatMap { $0.items.map(\.url) })
        guard visibleURLs.count < results.reduce(0, { $0 + $1.items.count }) else { return [:] }
        var hidden: [ScanCategory: HiddenSelection] = [:]
        for result in results {
            var count = 0
            var size: UInt64 = 0
            for item in result.items
            where selectedItems.contains(item.url) && !visibleURLs.contains(item.url) {
                count += 1
                size += item.size
            }
            if count > 0 { hidden[result.category] = HiddenSelection(count: count, size: size) }
        }
        return hidden
    }

    /// Shown instead of the table when the query keeps nothing. The field stays
    /// above it (in `sortBar`) so the user can see and fix the query.
    private var noMatchesView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34))
                .foregroundStyle(.primary.opacity(0.5))
            Text(L10n.tr("没有与 \(typedFilter.text) 匹配的文件", "No files match \(typedFilter.text)"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
            Text(L10n.tr("试试其他类型（例如 .mp4、.png、video）或其他名称。", "Try another type (e.g. .mp4, .png, video) or another name."))
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.6))
                .multilineTextAlignment(.center)
            Button(L10n.tr("清除筛选", "Clear filter")) {
                filterText = ""
            }
            .buttonStyle(.bordered)
            .tint(.primary)
            .controlSize(.regular)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var selectionControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                selectAllButton
                selectSafeButton
                deselectAllButton
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) { selectAllButton; selectSafeButton }
                deselectAllButton
            }
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .disabled(results.isEmpty)
    }

    private var selectAllButton: some View {
        Button(L10n.tr("全选", "Select All", "Выбрать всё")) {
            selectedItems = CleanupSelectionPolicy.allURLs(in: results)
        }
        .help(L10n.tr(
            "选择所有允许自动勾选的项目。需要手动检查的类别和可能的威胁保持不选。",
            "Selects all items eligible for automatic selection. Manual-review categories and Possible Threats stay unchecked.",
            "Выбирает все объекты, для которых разрешён автоматический выбор. Категории для ручной проверки и возможные угрозы остаются неотмеченными."))
    }

    private var selectSafeButton: some View {
        Button(L10n.tr("选择安全项目", "Select Safe Items", "Выбрать безопасные")) {
            selectedItems = CleanupSelectionPolicy.safeURLs(in: results)
        }
        .help(L10n.tr(
            "仅保留安全的临时文件、缓存、日志和残留文件。不选择个人数据、废纸篓或应用修改。",
            "Keeps safe temporary files, caches, logs and leftovers selected. Excludes personal data, Trash and application changes.",
            "Оставляет безопасные временные файлы, кэш, журналы и остатки. Личные данные, Корзина и изменения приложений не выбираются."))
    }

    private var deselectAllButton: some View {
        Button(L10n.tr("取消全选", "Deselect All", "Снять всё")) {
            selectedItems.removeAll()
        }
        .disabled(selectedItems.isEmpty)
    }

    private var sortControl: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.up.arrow.down")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Menu {
                Picker(L10n.tr("排序方式", "Sort by", "Сортировать по"), selection: $sort) {
                    ForEach(FileListSort.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(sort.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    /// Toggle selection of a single file by URL.
    private func toggle(_ url: URL) {
        if selectedItems.contains(url) {
            selectedItems.remove(url)
        } else {
            selectedItems.insert(url)
        }
    }

    /// Explicit category selection keeps review-only items available. Possible
    /// threats can only be cleared here; adding one requires its own checkbox.
    /// While a query is active this covers only the rows it shows: the same
    /// checkbox selects the filtered set, never the hidden one.
    private func toggleAll(_ category: ScanCategory) {
        selectedItems = CleanupSelectionPolicy.togglingCategory(
            category, in: selectableResults, selection: selectedItems
        )
    }
}