import Foundation
import MacCleanKit

/// What the Files → "Large & Old Files" section shows. Local fork: the section
/// is a "factory" scanner — recursively scan folders you pick (with thresholds
/// you set) and filter the results by type or name — instead of the old fixed
/// home + Downloads list. Select `.defaultLegacy` to get the old screen back.
public enum FactoryPageStyle: String, CaseIterable, Sendable {
    case factory = "factory"
    case defaultLegacy = "default_legacy"

    /// A single `UserDefaults` string, like the app's other small choices.
    public static let defaultsKey = "files.largeOldFilesView"

    public static var current: FactoryPageStyle {
        let raw = UserDefaults.standard.string(forKey: defaultsKey)
        return raw.flatMap(FactoryPageStyle.init(rawValue:)) ?? .factory
    }

    public var label: String {
        switch self {
        case .factory: L10n.tr("位置与筛选", "Locations & filters")
        case .defaultLegacy: L10n.tr("默认（个人目录与下载）", "Default (Home & Downloads)")
        }
    }

    /// How the Logs / settings screens describe each option.
    public var subtitle: String {
        switch self {
        case .factory:
            L10n.tr("递归扫描你添加的文件夹，并按类型或名称筛选结果",
                    "Recursively scan folders you add, and filter results by type or name")
        case .defaultLegacy:
            L10n.tr("过去的行为：个人目录（除 Library）与下载，固定 50 MB 阈值",
                    "Previous behavior: Home (minus Library) and Downloads, fixed 50 MB threshold")
        }
    }
}