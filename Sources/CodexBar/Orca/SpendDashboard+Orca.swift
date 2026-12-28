import CodexBarCore
import Foundation

extension SpendDashboardSource {
    struct OrcaCodexSourceContext: Sendable {
        let ambientHome: String
        let hasExplicitCodexHome: Bool
        let orcaRoots: [URL]
        let orcaEnabled: Bool

        func options(
            for account: CodexVisibleAccount?,
            homePath: String?) -> (includeOrcaSessions: Bool, additionalCodexSessionsRoots: [URL])
        {
            let source = account?.selectionSource ?? .liveSystem
            let includeOrca = self.orcaEnabled
                && source == .liveSystem
                && homePath == self.ambientHome
                && !self.hasExplicitCodexHome
            return (includeOrca, includeOrca ? self.orcaRoots : [])
        }
    }

    @MainActor
    static func orcaCodexSourceContext(settings: SettingsStore, store: UsageStore) -> OrcaCodexSourceContext {
        let ambientHome = CodexHomeScope.ambientHomeURL(env: store.environmentBase).standardizedFileURL.path
        let hasExplicitCodexHome = store.environmentBase["CODEX_HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let orcaRoots = settings.orcaLocalHistoryEnabled && !hasExplicitCodexHome
            ? OrcaLocalPaths.codexSessionsRoots(environment: store.environmentBase)
            : []
        return OrcaCodexSourceContext(
            ambientHome: ambientHome,
            hasExplicitCodexHome: hasExplicitCodexHome,
            orcaRoots: orcaRoots,
            orcaEnabled: settings.orcaLocalHistoryEnabled)
    }

    static func orcaExtraRootsCacheToken(_ roots: [URL]) -> String {
        roots
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
            .sorted()
            .joined(separator: ",")
    }
}
