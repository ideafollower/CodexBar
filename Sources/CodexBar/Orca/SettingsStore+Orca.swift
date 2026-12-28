import CodexBarCore
import Foundation

extension SettingsStore {
    /// Machine-local Orca session history for Antigravity, Codex, and Claude (default on).
    var orcaLocalHistoryEnabled: Bool {
        get { self.defaultsState.orcaLocalHistoryEnabled }
        set {
            let changed = self.defaultsState.orcaLocalHistoryEnabled != newValue
            self.setDefault(\.orcaLocalHistoryEnabled, newValue, key: "orcaLocalHistoryEnabled")
            if changed { self.costUsageSettingsRevision &+= 1 }
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var claudeAdditionalConfigHomes: [String] {
        // Provider-specific by design: extra Claude config homes live on the Claude provider config entry.
        get { self.configSnapshot.providerConfig(for: .claude)?.claudeAdditionalConfigHomes ?? [] }
        set {
            var seen: Set<String> = []
            let normalized = newValue.compactMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
                return seen.insert(trimmed).inserted ? trimmed : nil
            }
            // Provider-specific by design: extra Claude config homes live on the Claude provider config entry.
            self.updateProviderConfig(provider: .claude) {
                $0.claudeAdditionalConfigHomes = normalized.isEmpty ? nil : normalized
            }
        }
    }
}
