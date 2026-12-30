import CodexBarCore
import Foundation

extension UsageStore {
    func orcaAntigravityHistoryScope(
        environment: [String: String],
        additionalProfileHomes: [String]) -> String
    {
        CostUsageFetcher.antigravityHistoryScope(
            environment: environment,
            additionalProfileHomes: additionalProfileHomes,
            includeOrcaSessions: self.settings.orcaLocalHistoryEnabled,
            includeT3Sessions: self.settings.t3AntigravityLocalHistoryEnabled)
    }

    func orcaAndExtraLocalSourcesScopeSignature(
        for provider: UsageProvider,
        scope: (codexHomePath: String?, signature: String)) -> String?
    {
        // Provider-specific by design: Orca and extra local config homes apply only to Antigravity,
        // ambient Codex, combined Claude, and Claude-fallback Vertex AI snapshots.
        switch provider {
        case .antigravity:
            return "orca=\(self.settings.orcaLocalHistoryEnabled)|t3=\(self.settings.t3AntigravityLocalHistoryEnabled)"
        case .claude:
            guard self.claudeTokenCostConfigDirectory == nil else { return nil }
            let extra = self.settings.claudeAdditionalConfigHomes.joined(separator: "\0")
            return "orca=\(self.settings.orcaLocalHistoryEnabled)|claudeHomes=\(extra)"
        case .vertexai:
            guard !self.isEnabled(.claude) else { return nil }
            let extra = self.settings.claudeAdditionalConfigHomes.joined(separator: "\0")
            return "orca=\(self.settings.orcaLocalHistoryEnabled)|claudeHomes=\(extra)"
        case .codex:
            guard scope.codexHomePath == nil else { return nil }
            let extraRoots = self.orcaCodexSessionsRoots(codexHomePath: nil)
                .map(\.path)
                .joined(separator: "\0")
            return "orca=\(self.shouldIncludeOrcaCodexSessions)|orcaCodexRoots=\(extraRoots)"
        default:
            return nil
        }
    }

    var shouldIncludeOrcaCodexSessions: Bool {
        self.settings.orcaLocalHistoryEnabled
            && (self.settings.codexLocalSessionCostLedgerEnabled || self.settings.codexActiveSource == .liveSystem)
            && self.environmentBase["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    func orcaCodexSessionsRoots(codexHomePath: String?) -> [URL] {
        guard codexHomePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              self.shouldIncludeOrcaCodexSessions
        else { return [] }
        return OrcaLocalPaths.codexSessionsRoots(environment: self.environmentBase)
    }

    func orcaAdditionalCodexSessionsRoots(for provider: UsageProvider, scopedCodexHomePath: String?) -> [URL] {
        // Provider-specific by design: only the ambient Codex ledger opts into local Orca roots.
        guard provider == .codex else { return [] }
        return self.orcaCodexSessionsRoots(codexHomePath: scopedCodexHomePath)
    }
}
