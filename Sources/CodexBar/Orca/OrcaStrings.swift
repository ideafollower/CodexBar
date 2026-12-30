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

    // MARK: - Token Activity Chart Style

    static var tokenActivityChartStyleLabel: String {
        self.localized(en: "Chart style", zhHans: "图表类型")
    }

    static var tokenActivityChartBar: String {
        self.localized(en: "Bar", zhHans: "柱状图")
    }

    static var tokenActivityChartGrid: String {
        self.localized(en: "Grid", zhHans: "格子图")
    }

    static var tokenActivityPeakLabel: String {
        self.localized(en: "Peak", zhHans: "峰值")
    }

    static var tokenActivityDailyBarCaption: String {
        self.localized(
            en: "Scroll horizontally to browse the last year. Click a bar to filter by day.",
            zhHans: "支持横向滚动查看近一年记录，点击柱条可按天筛选。")
    }

    // MARK: - Provider Display Order

    static var providerOrderSectionTitle: String {
        self.localized(en: "Provider display order", zhHans: "提供商展示顺序")
    }

    static var providerOrderFooter: String {
        self.localized(
            en: "Controls the order of enabled providers in the menu bar switcher, " +
                "Overview tab, and separate menu bar icons.",
            zhHans: "控制已开启提供商在菜单栏顶部切换栏、概览页以及独立菜单栏图标中的展示顺序。")
    }

    static var providerOrderWeeklyResetNotice: String {
        self.localized(
            en: "Sorted by weekly reset time. Adjusting order below switches to custom order.",
            zhHans: "当前启用了「按每周重置排序」，调整下方顺序将自动切换为自定义顺序。")
    }

    static var providerOrderEmptyState: String {
        self.localized(
            en: "Enable at least two providers to reorder them.",
            zhHans: "至少开启两个提供商后可调整展示顺序。")
    }

    static var providerOrderMoveUp: String {
        self.localized(en: "Move up", zhHans: "上移")
    }

    static var providerOrderMoveDown: String {
        self.localized(en: "Move down", zhHans: "下移")
    }

    static var providerOrderMoveToTop: String {
        self.localized(en: "Move to top", zhHans: "置顶")
    }
}
