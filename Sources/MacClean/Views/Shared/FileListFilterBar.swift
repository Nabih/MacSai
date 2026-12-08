import SwiftUI
import MacCleanKit

/// The search field above a scan-results list: type `mp4` (or `.mp4`, `video`,
/// `mp4|mov`) to keep only those types, type any word to match names and
/// paths. Filtering happens while the user types; the list itself stays
/// unfiltered, so clearing the field brings every row back.
struct FileListFilterBar: View {
    let theme: ModuleTheme
    @Binding var text: String
    /// Files left after filtering, and the total, for the live "12 of 340"
    /// readout. `nil` while no query is active.
    let matchCount: Int?
    let totalCount: Int

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(
                L10n.tr("按名称或类型筛选（例如 .mp4、video、invoice）", "Filter by name or type (e.g. .mp4, video, invoice)"),
                text: $text
            )
            .textFieldStyle(.plain)
            .font(.caption)
            .focused($isFocused)
            .onSubmit { isFocused = false }

            if let matchCount {
                Text("\(matchCount.formatted()) / \(totalCount.formatted())")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !text.isEmpty {
                Button {
                    text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(L10n.tr("清除筛选", "Clear filter"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isFocused ? AnyShapeStyle(theme.buttonGradient) : AnyShapeStyle(.primary.opacity(0.12)),
                    lineWidth: 1
                )
        }
    }
}