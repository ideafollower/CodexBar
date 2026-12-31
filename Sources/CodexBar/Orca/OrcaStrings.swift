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

    static var includeT3AntigravityUsageTitle: String {
        self.localized(en: "Include T3 Antigravity local usage", zhHans: "包含 T3 Antigravity 本地用量")
    }

    static var includeT3AntigravityUsageHelp: String {
        self.localized(
            en: "Automatically scan Antigravity local usage under ~/.t3/userdata/providers/antigravity/*. " +
                "Does not change sign-in or live quotas.",
            zhHans: "自动扫描 ~/.t3/userdata/providers/antigravity/* 下的 Antigravity 本地用量。" +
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

    static var tokenActivityVisiblePeakLabel: String {
        self.localized(en: "Visible peak", zhHans: "当前区间峰值")
    }

    static var tokenActivityYearPeakLabel: String {
        self.localized(en: "Year peak", zhHans: "全年峰值")
    }

    static var tokenActivityDailyBarCaption: String {
        self.localized(
            en: "Scroll horizontally to browse the last year. Click a bar to filter by day.",
            zhHans: "支持横向滚动查看近一年记录，点击柱条可按天筛选。")
    }

    // MARK: - Daily Ledger Sort & Pagination

    static var dailyLedgerSortLabel: String {
        self.localized(en: "Sort by", zhHans: "排序")
    }

    static var dailyLedgerSortDay: String {
        self.localized(en: "Date", zhHans: "日期")
    }

    static var dailyLedgerSortTokens: String {
        self.localized(en: "Tokens", zhHans: "Token 用量")
    }

    static var dailyLedgerSortRequests: String {
        self.localized(en: "Requests", zhHans: "请求数量")
    }

    static var dailyLedgerSortSpend: String {
        self.localized(en: "Estimated spend", zhHans: "估算支出")
    }

    static var dailyLedgerSortDescendingHelp: String {
        self.localized(en: "Descending (highest or newest first)", zhHans: "降序（从高到低 / 最新在前）")
    }

    static var dailyLedgerSortAscendingHelp: String {
        self.localized(en: "Ascending (lowest or oldest first)", zhHans: "升序（从低到高 / 最早在前）")
    }

    static var dailyLedgerPageSizeLabel: String {
        self.localized(en: "Rows per page", zhHans: "每页条数")
    }

    static func dailyLedgerPageSizeOption(_ count: Int) -> String {
        self.localized(
            en: "\(count) / page",
            zhHans: "每页 \(count) 条")
    }

    static func dailyLedgerRangeSummary(start: Int, end: Int, total: Int) -> String {
        self.localized(
            en: "Showing \(start)–\(end) of \(total) days",
            zhHans: "第 \(start)–\(end) 条，共 \(total) 天")
    }

    static var dailyLedgerPreviousPage: String {
        self.localized(en: "Previous", zhHans: "上一页")
    }

    static var dailyLedgerNextPage: String {
        self.localized(en: "Next", zhHans: "下一页")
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

    // MARK: - Remote Cost Nodes

    static var remoteNodesSectionTitle: String {
        self.localized(en: "Remote host nodes", zhHans: "远程主机节点（Linux / Mac）")
    }

    static var remoteNodesAddButton: String {
        self.localized(en: "Add node", zhHans: "添加节点")
    }

    static var remoteNodesEmptyHint: String {
        self.localized(
            en: "Pull local token and cost usage from remote Linux or Mac hosts running `codexbar serve`. " +
                "Aggregates into Usage & Spend and this Mac's HTTP server.",
            zhHans: "从运行 `codexbar serve` 的远端 Linux 或 Mac 主机拉取本地 Token 与支出记录，" +
                "自动汇总到「用量与支出」及本机 HTTP 服务器。")
    }

    static var remoteNodesTestButton: String {
        self.localized(en: "Test", zhHans: "测试")
    }

    static var remoteNodesEditButton: String {
        self.localized(en: "Edit", zhHans: "编辑")
    }

    static var remoteNodesDeleteButton: String {
        self.localized(en: "Delete node", zhHans: "删除节点")
    }

    static func remoteNodesTestSuccess(providers: Int, version: String?) -> String {
        let suffix = version.map { " · v\($0)" } ?? ""
        return self.localized(
            en: "OK (\(providers) providers\(suffix))",
            zhHans: "已连通（\(providers) 个来源\(suffix)）")
    }

    static var remoteNodesTestFailed: String {
        self.localized(en: "Connection failed", zhHans: "连接失败")
    }

    static var remoteNodesAddSheetTitle: String {
        self.localized(en: "Add Remote Host Node", zhHans: "添加远程主机节点")
    }

    static var remoteNodesEditSheetTitle: String {
        self.localized(en: "Edit Remote Host Node", zhHans: "编辑远程主机节点")
    }

    static var remoteNodesNameLabel: String {
        self.localized(en: "Name", zhHans: "节点名称")
    }

    static var remoteNodesURLLabel: String {
        self.localized(en: "Server URL", zhHans: "服务地址")
    }

    static var remoteNodesTokenLabel: String {
        self.localized(en: "Bearer Token", zhHans: "服务器令牌")
    }

    static var remoteNodesEnabledLabel: String {
        self.localized(en: "Enabled", zhHans: "启用")
    }

    static var remoteNodesLinuxCommandHint: String {
        self.localized(en: "Start on remote Linux host:", zhHans: "远端 Linux 主机启动命令示例：")
    }

    static var remoteNodesCopyCommand: String {
        self.localized(en: "Copy", zhHans: "复制")
    }

    static var remoteNodesSaveButton: String {
        self.localized(en: "Save", zhHans: "保存")
    }
}
