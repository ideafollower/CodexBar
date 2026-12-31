import CodexBarCore
import Foundation

extension SettingsStore {
    /// Configured remote CodexBar HTTP server nodes (`codexbar serve`) whose local token/cost
    /// usage is aggregated into Usage & Spend and this Mac's own HTTP server.
    var remoteCostNodes: [RemoteCostNodeConfig] {
        get { self.defaultsState.remoteCostNodes }
        set {
            let changed = self.defaultsState.remoteCostNodes != newValue
            self.defaultsState.remoteCostNodes = newValue
            try? RemoteCostNodeStore.save(newValue)
            if changed {
                self.costUsageSettingsRevision &+= 1
                self.noteBackgroundWorkSettingsChanged()
            }
        }
    }

    var remoteCostNodesFingerprint: String {
        RemoteCostNodeStore.fingerprint(nodes: self.remoteCostNodes)
    }
}
