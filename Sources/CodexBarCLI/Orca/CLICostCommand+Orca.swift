import CodexBarCore
import Foundation

extension CodexBarCLI {
    /// Providers whose local session ledgers publish conversation rows (including Antigravity).
    // Provider-specific by design: Codex, Claude, Pi, and Antigravity local ledgers emit conversation rows.
    static let orcaSessionGroupingProviders: Set<UsageProvider> = [.codex, .claude, .pi, .antigravity]

    static func orcaLocalHistoryEnabledFromDefaults() -> Bool {
        Self.boolFromAppDefaults("orcaLocalHistoryEnabled") ?? true
    }

    static func t3AntigravityLocalHistoryEnabledFromDefaults() -> Bool {
        Self.boolFromAppDefaults("t3AntigravityLocalHistoryEnabled") ?? true
    }

    static func orcaLocalSourcesFingerprint() -> String {
        let includeOrca = Self.orcaLocalHistoryEnabledFromDefaults()
        let includeT3 = Self.t3AntigravityLocalHistoryEnabledFromDefaults()
        return "|orca=\(includeOrca)|t3=\(includeT3)"
    }

    static func serveCostPeriod(daysParam: String?) throws -> CostReportingPeriod {
        guard let rawDays = daysParam?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDays.isEmpty
        else {
            return Self.costReportingPeriodFromDefaults()
        }
        guard let days = Int(rawDays), (1...3650).contains(days) else {
            throw CLIArgumentError("Invalid days '\(rawDays)'.")
        }
        return .rolling(days: days)
    }

    static func orcaClaudeAdditionalConfigHomes(from config: CodexBarConfig) -> [String] {
        // Provider-specific by design: extra Claude config homes are stored on the Claude provider config.
        config.providerConfig(for: UsageProvider.claude.instanceID)?.claudeAdditionalConfigHomes ?? []
    }

    static func orcaSupportsCostGrouping(_ provider: UsageProvider, groupBy: CostGroupBy) -> Bool {
        switch groupBy {
        case .none: true
        case .project: self.costGroupingProviders.contains(provider)
        case .session: self.orcaSessionGroupingProviders.contains(provider)
        }
    }

    static func orcaRenderTokensOnlySessionCostText(
        provider: UsageProvider,
        name: String,
        snapshot: CostUsageTokenSnapshot,
        groupBy: CostGroupBy,
        useColor: Bool) -> String?
    {
        guard groupBy == .session, Self.orcaSessionGroupingProviders.contains(provider) else { return nil }
        let header = Self.costHeaderLine("\(name) Token History", useColor: useColor)
        return Self.renderSessionCostText(
            provider: provider,
            header: header,
            snapshot: snapshot,
            hintOverride: "Local token history · dollar costs unavailable")
    }
}
