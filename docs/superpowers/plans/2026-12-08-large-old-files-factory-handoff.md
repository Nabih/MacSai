# Large & Old Files: factory screen, filter, and the scan-scope fix

Local work, 2026-12-08. Not upstreamed. Branch `local/large-old-files-filter`:
code commit `bf37749` on top of upstream `afc252e`, then a docs-only commit
adding this note.

This note exists so the work can be rebuilt and the reasoning recovered without
re-reading the conversation that produced it.

## What this branch changes

1. **The scan-scope bug (the reason the work started).** After the factory
   screen landed, the Large & Old Files scan returned only a handful of old
   tool binaries instead of the full large-file set.
2. **The factory screen** for Large & Old Files: live filter, folder picker,
   sort control, and a layout that survives tens of thousands of rows.
3. **Filter-aware selection:** the per-category checkbox covers only the rows
   the filter shows, and headers warn when selected files are hidden.

## The bug: the age threshold was filtering the walk

`FactoryView` passes "old = 6 months" as `minAge`, and `LargeOldFilesModule`
used to hand that straight to `ScanTarget`. `TargetedScanner` applies
`minAge` **during** the walk, so every file modified in the last six months was
discarded before it could ever be classified as large. The walk therefore only
ever returned files that were both large and old.

Measured on the real disk before the fix:

| Configuration | Files | Size |
| --- | --- | --- |
| ≥ 50 MB, no age filter | 542 | 247 GB |
| ≥ 10 MB, 6-month age filter on the walk | 2 | 0.2 GB |

The size filter was never the problem; the age filter was.

### The fix

- The walk is **size-only**. `LargeOldFilesModule.targets(...)` no longer takes
  `minAge` at all, so the footgun cannot be reintroduced by a caller.
- Age **classifies** results: `splitLargeAndOld(oldThreshold: minAge ??
  defaultOldThreshold)`. `defaultOldThreshold` is 180 days.
- Nothing else about `ScanTarget.minAge` changed: age-defined categories in
  `SimpleCategories.swift` still legitimately filter the walk.

End-to-end check with the module's own Factory defaults (10 MB floor, 6 months
old, Home + Downloads): **1201 files / 315.33 GB** classified large (including
9.97/9.47/9.35 GB ComfyUI-Shared safetensors, 9.84 GB under `~/.mlx-serve`, and
a 9.32 GB `train.parquet`) plus **16 files / 628.3 MB** old. That matches the
set the user originally expected to see.

## Filter and selection behaviour

- `FileListFilter` matches names, paths and types, and is applied off the main
  thread; `FileListRows.flatten` rebuilds only when its inputs change.
- **A category checkbox selects only the rows the filter shows.** `toggleAll`
  routes through `selectableResults` (the query applied to the full results),
  so ticking "Large Files" while filtered cannot queue a hidden file. With no
  query it behaves exactly as before.
- Unchecking is symmetric: when every visible row of a category is ticked,
  clicking clears just those; ticks made outside the filter stay.
- `HiddenSelection` (count + size per category) is computed by diffing the full
  scan against the visible rows. The header appends `· N hidden` in orange with
  a tooltip giving the count and byte size, because a bulk Clean would otherwise
  remove files the user cannot see.
- Filtering never clears an existing selection. Rows selected outside the
  filter stay selected and count toward the module's selected size; the header
  warning is what makes that visible.

## Files

| File | Role |
| --- | --- |
| `Sources/MacClean/Modules/LargeOldFiles/LargeOldFilesModule.swift` | Size-only walk, age classification, `targets(...)`, folder summaries |
| `Sources/MacClean/Views/Files/FactoryView.swift` | The Large & Old Files screen |
| `Sources/MacClean/Views/Files/FactoryLegacyView.swift` | Renamed from `LargeOldFilesView.swift`; kept behind `FactoryPageStyle` |
| `Sources/MacCleanKit/FileListFilter.swift` | Query parsing and filtering |
| `Sources/MacClean/Views/Shared/FileListFilterBar.swift` | Filter field + match count |
| `Sources/MacClean/Views/Shared/FileListView.swift` | `selectableResults`, `hiddenSelection`, category toggling |
| `Sources/MacCleanKit/FileListRows.swift` | `HiddenSelection`, header model, `flatten(...)` |
| `Sources/MacClean/Views/Shared/FileTableView.swift` | Header rendering, incl. the hidden-selection suffix |
| `Sources/MacClean/Modules/Factory/FactoryModule.swift`, `Sources/MacCleanKit/FactoryPageStyle.swift` | Screen scaffolding and the legacy/factory switch |

## Verify

```bash
swift build
swift test --filter "FileListRowsTests|CleanupSelectionPolicyTests|FileTableViewTests|RescanStaleFileListTests|LargeOldFilesSplitterTests"
```

Last run: build clean, 22 policy + 12 `FileListRows` + 9 `FileTableView` +
21 `RescanStaleFileList` + 21 `LargeOldFilesSplitter` tests, 0 failures.

Manual check on the Large & Old Files screen: scan with the Factory defaults and
confirm the large set is in the hundreds of files and tens of GB (not a handful
of old binaries). Then type a filter, tick a category header, and confirm the
header reports `N/M selected · K hidden` when selected rows fall outside the
query.

## Build and install

```bash
BUILD_ARCHS="--arch $(uname -m)" ./scripts/build-dmg.sh --app-only   # .build/dmg/Mac Sai.app
./scripts/dev-install.sh                                             # replace /Applications/Mac Sai.app
```

`dev-install.sh` re-signs with a Developer ID identity if one exists so Full
Disk Access survives rebuilds. **This Mac has no such identity**, so installs
are ad-hoc signed and macOS may ask for Full Disk Access again after each one
(System Settings → Privacy & Security → Full Disk Access).

## Remotes and restore

- `origin` → `https://github.com/iliyami/MacSai.git` (upstream, pull-only in
  practice; `remote.pushDefault` is set to `fork` so a bare `git push` cannot
  land there).
- `fork` → `https://github.com/Nabih/MacSai.git` (Nabih's public fork, branch
  `local/large-old-files-filter` tracked).

```bash
git clone https://github.com/Nabih/MacSai.git
cd MacSai && git checkout local/large-old-files-filter
```

## Caveats

- The clone this work was produced in is **shallow**; the branch is safe on the
  fork, but local history is trimmed.
- `brew upgrade --cask mac-sai` (or installing a release) replaces the
  `/Applications` copy with the released build and drops this branch's changes
  from that install.
- Still open from review: `LargeOldFilesModule.init(minAge:)` keeps a name that
  now means "old threshold", not "walk filter". Renaming it to
  `oldThreshold` touches the module and one call site in `FactoryView`; it was
  deliberately left alone pending a decision.
- The screen was verified by building and by unit tests; the rendered UI has not
  been screenshotted or click-tested by the agent.
