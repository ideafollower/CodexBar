import Foundation

/// Standalone bilingual (`en` / `zh-Hans`) copy for Orca-specific settings UI.
/// Keeping these strings out of the 24 upstream `.lproj/Localizable.strings` catalogs avoids
/// recurring merge conflicts when syncing with upstream CodexBar.
enum OrcaStrings {
    private static var prefersChinese: Bool {
        let lproj = localizedBundle().bundleURL.lastPathComponent.lowercased()
        return lproj == "zh-hans.lproj" || lproj == "zh-hant.lproj"
    }

    private static func localized(en: String, zhHans: String) -> String {
        self.prefersChinese ? zhHans : en
    }

    static var includeOrcaLocalUsageTitle: String {
        self.localized(en: "Include Orca local usage", zhHans: "包含 Orca 本地用量")
    }

    static var includeOrcaLocalUsageHelp: String {
        self.localized(
            en: "Combine local Antigravity, Codex, and Claude usage recorded by Orca on this Mac. " +
                "Does not change sign-in or live quotas.",
            zhHans: "合并本机 Orca 记录的 Antigravity、Codex 和 Claude 本地用量。" +
                "不影响登录或实时配额。")
    }

    static var additionalClaudeConfigHomesTitle: String {
        self.localized(en: "Additional Claude config homes", zhHans: "额外的 Claude 配置目录")
    }

    static var additionalClaudeConfigHomesSubtitle: String {
        self.localized(
            en: "Optional. Select extra Claude config directories (custom CLAUDE_CONFIG_DIR " +
                "or projects folders) to combine local token and cost history. Does not change " +
                "sign-in or quotas.",
            zhHans: "可选。选择额外的 Claude 配置目录（自定义 CLAUDE_CONFIG_DIR 或 projects 目录）" +
                "以合并本地 Token 和费用历史。不影响登录或配额。")
    }
}
