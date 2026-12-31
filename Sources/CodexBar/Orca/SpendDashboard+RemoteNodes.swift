import CodexBarCore
import Foundation

extension SpendDashboardSource {
    static func loadCachedRemoteCostInputs(
        nodes: [RemoteCostNodeConfig],
        cacheDirectory: URL? = nil) -> [SpendDashboardModel.ProviderInput]
    {
        let active = nodes.filter { $0.enabled && $0.normalizedBaseURL() != nil }
        guard !active.isEmpty else { return [] }
        var inputs: [SpendDashboardModel.ProviderInput] = []
        for node in active {
            guard let snapshots = RemoteCostNodeCache.loadSnapshots(
                for: node, cacheDirectory: cacheDirectory)
            else { continue }
            for item in snapshots {
                inputs.append(Self.makeRemoteProviderInput(item))
            }
        }
        return inputs
    }

    static func loadRemoteCostInputs(
        nodes: [RemoteCostNodeConfig],
        historyDays: Int,
        force: Bool,
        cacheDirectory: URL? = nil,
        transport: RemoteCostNodeFetcher.HTTPTransport? = nil) async -> (
        inputs: [SpendDashboardModel.ProviderInput],
        failedSourceIDs: Set<String>)
    {
        let active = nodes.filter { $0.enabled && $0.normalizedBaseURL() != nil }
        guard !active.isEmpty else { return ([], []) }

        let results = await RemoteCostNodeFetcher.fetchAll(
            nodes: active,
            historyDays: historyDays,
            forceRefresh: force,
            useCacheFallback: true,
            cacheDirectory: cacheDirectory,
            transport: transport)

        var inputs: [SpendDashboardModel.ProviderInput] = []
        var failed: Set<String> = []
        for result in results {
            if result.snapshots.isEmpty, result.error != nil {
                failed.insert("remote:\(result.node.id)")
                continue
            }
            for item in result.snapshots {
                inputs.append(Self.makeRemoteProviderInput(item))
            }
        }
        return (inputs, failed)
    }

    private static func makeRemoteProviderInput(
        _ item: RemoteCostProviderSnapshot) -> SpendDashboardModel.ProviderInput
    {
        let providerName = ProviderDescriptorRegistry.descriptor(for: item.provider).metadata.displayName
        return SpendDashboardModel.ProviderInput(
            id: "remote:\(item.nodeID):\(item.provider.rawValue)",
            provider: item.provider,
            displayName: "\(providerName) · \(item.nodeName)",
            modelProviderName: providerName,
            snapshot: item.snapshot,
            sourceKind: .localHistory)
    }
}
