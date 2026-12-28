import CodexBarCore
import Foundation

extension ClaudeProviderImplementation {
    @MainActor
    func orcaAdditionalConfigHomesDescriptor(
        context: ProviderSettingsContext) -> ProviderSettingsDirectoryListDescriptor
    {
        ProviderSettingsDirectoryListDescriptor(
            id: "claude-additional-config-homes",
            title: OrcaStrings.additionalClaudeConfigHomesTitle,
            subtitle: OrcaStrings.additionalClaudeConfigHomesSubtitle,
            binding: context.binding(\.claudeAdditionalConfigHomes))
    }

    @MainActor
    func orcaScannedCostProjectsRoots(context: ProviderSettingsContext) -> [URL] {
        ClaudeConfigPaths.costProjectsRoots(
            environment: context.store.environmentBase,
            includeOrcaSessions: context.settings.orcaLocalHistoryEnabled,
            additionalConfigHomes: context.settings.claudeAdditionalConfigHomes)
    }
}
