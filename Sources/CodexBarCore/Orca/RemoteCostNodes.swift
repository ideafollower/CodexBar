#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Configuration for a remote CodexBar HTTP server (`codexbar serve`) whose local token/cost
/// history should be aggregated alongside this machine's local usage.
public struct RemoteCostNodeConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var bearerToken: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        baseURL: String,
        bearerToken: String = "",
        enabled: Bool = true)
    {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.enabled = enabled
    }

    public var displayName: String {
        let trimmed = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let host = self.normalizedBaseURL()?.host, !host.isEmpty { return host }
        return self.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var trimmedToken: String? {
        let trimmed = self.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func normalizedBaseURL() -> URL? {
        var raw = self.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("\0") else { return nil }
        while raw.hasSuffix("/") {
            raw.removeLast()
        }
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else { return nil }

        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        for suffix in ["/dashboard/v1/snapshot", "/cost", "/usage", "/health"] where path.hasSuffix(suffix) {
            path = String(path.dropLast(suffix.count))
            break
        }
        components.path = path
        return components.url
    }

    public func costURL(historyDays: Int, forceRefresh: Bool = false) -> URL? {
        guard let base = self.normalizedBaseURL(),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/cost"
        var items = [
            URLQueryItem(name: "days", value: String(max(1, min(historyDays, 3650)))),
            URLQueryItem(name: "localOnly", value: "1"),
        ]
        if forceRefresh {
            items.append(URLQueryItem(name: "refresh", value: "1"))
        }
        components.queryItems = items
        return components.url
    }

    public func healthURL() -> URL? {
        guard let base = self.normalizedBaseURL(),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/health"
        components.query = nil
        return components.url
    }
}

public enum RemoteCostNodeStore {
    public static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> URL?
    {
        guard let home = Self.safeHomeDirectory(environment: environment, homeDirectory: homeDirectory) else {
            return nil
        }
        return home
            .appendingPathComponent(".codexbar", isDirectory: true)
            .appendingPathComponent("remote-cost-nodes.json", isDirectory: false)
    }

    public static func defaultCacheDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> URL?
    {
        guard let home = Self.safeHomeDirectory(environment: environment, homeDirectory: homeDirectory) else {
            return nil
        }
        #if os(macOS)
        let caches = home.appendingPathComponent("Library/Caches", isDirectory: true)
        #else
        let caches = home.appendingPathComponent(".cache", isDirectory: true)
        #endif
        return caches
            .appendingPathComponent("CodexBar", isDirectory: true)
            .appendingPathComponent("remote-cost-nodes", isDirectory: true)
    }

    public static func load(
        fileURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> [RemoteCostNodeConfig]
    {
        guard let url = fileURL ?? self.defaultFileURL(environment: environment, homeDirectory: homeDirectory),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([RemoteCostNodeConfig].self, from: data)
        else { return [] }
        return decoded
    }

    public static func save(
        _ nodes: [RemoteCostNodeConfig],
        fileURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) throws
    {
        guard let url = fileURL ?? self.defaultFileURL(environment: environment, homeDirectory: homeDirectory) else {
            return
        }
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(nodes)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func fingerprint(nodes: [RemoteCostNodeConfig]) -> String {
        let enabled = nodes
            .filter { $0.enabled && $0.normalizedBaseURL() != nil }
            .sorted { $0.id < $1.id }
        guard !enabled.isEmpty else { return "none" }
        let raw = enabled.map { node in
            let tokenDigest = node.trimmedToken.map { Self.sha256($0) } ?? "no-token"
            return "\(node.id)|\(node.displayName)|\(node.normalizedBaseURL()?.absoluteString ?? "")|\(tokenDigest)"
        }.joined(separator: "\n")
        return Self.sha256(raw)
    }

    public static func fingerprint(
        fileURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> String
    {
        self.fingerprint(nodes: self.load(
            fileURL: fileURL,
            environment: environment,
            homeDirectory: homeDirectory))
    }

    private static func sha256(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func safeHomeDirectory(
        environment: [String: String],
        homeDirectory: URL?) -> URL?
    {
        let hostHome = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL.resolvingSymlinksInPath().path
        let underTests = TestProcessSafety.isRunning
            || TestProcessSafety.isRunningUnderTests(environment: environment)

        let resolved: URL
        let isSynthetic: Bool
        if let homeDirectory {
            resolved = homeDirectory.standardizedFileURL
            isSynthetic = resolved.resolvingSymlinksInPath().path != hostHome
        } else if let rawHome = environment["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHome.isEmpty,
                  rawHome.hasPrefix("/"),
                  !rawHome.contains("\0")
        {
            resolved = URL(fileURLWithPath: rawHome, isDirectory: true).standardizedFileURL
            isSynthetic = resolved.resolvingSymlinksInPath().path != hostHome
        } else {
            resolved = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            isSynthetic = false
        }

        if underTests, !isSynthetic {
            return nil
        }
        return resolved
    }
}

public struct RemoteCostProviderSnapshot: Sendable, Equatable {
    public let nodeID: String
    public let nodeName: String
    public let provider: UsageProvider
    public let snapshot: CostUsageTokenSnapshot

    public init(
        nodeID: String,
        nodeName: String,
        provider: UsageProvider,
        snapshot: CostUsageTokenSnapshot)
    {
        self.nodeID = nodeID
        self.nodeName = nodeName
        self.provider = provider
        self.snapshot = snapshot
    }
}

public struct RemoteCostNodeFetchResult: Sendable, Equatable {
    public let node: RemoteCostNodeConfig
    public let snapshots: [RemoteCostProviderSnapshot]
    public let fromCache: Bool
    public let error: String?

    public init(
        node: RemoteCostNodeConfig,
        snapshots: [RemoteCostProviderSnapshot],
        fromCache: Bool = false,
        error: String? = nil)
    {
        self.node = node
        self.snapshots = snapshots
        self.fromCache = fromCache
        self.error = error
    }
}

public struct RemoteCostNodeTestResult: Sendable, Equatable {
    public let reachable: Bool
    public let authorized: Bool
    public let serverVersion: String?
    public let providerCount: Int
    public let errorMessage: String?

    public init(
        reachable: Bool,
        authorized: Bool,
        serverVersion: String? = nil,
        providerCount: Int = 0,
        errorMessage: String? = nil)
    {
        self.reachable = reachable
        self.authorized = authorized
        self.serverVersion = serverVersion
        self.providerCount = providerCount
        self.errorMessage = errorMessage
    }
}

public enum RemoteCostNodeCache {
    public static func cacheFileURL(
        forNodeID nodeID: String,
        cacheDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> URL?
    {
        guard let dir = cacheDirectory
            ?? RemoteCostNodeStore.defaultCacheDirectory(environment: environment, homeDirectory: homeDirectory)
        else { return nil }
        let safe = nodeID.map { character -> Character in
            if character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_") {
                return character
            }
            return "_"
        }
        let filename = String(safe).isEmpty ? "node" : String(safe)
        return dir.appendingPathComponent("\(filename).json", isDirectory: false)
    }

    public static func save(
        data: Data,
        forNodeID nodeID: String,
        cacheDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil)
    {
        guard let url = self.cacheFileURL(
            forNodeID: nodeID,
            cacheDirectory: cacheDirectory,
            environment: environment,
            homeDirectory: homeDirectory)
        else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {}
    }

    public static func loadSnapshots(
        for node: RemoteCostNodeConfig,
        cacheDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> [RemoteCostProviderSnapshot]?
    {
        guard let url = self.cacheFileURL(
            forNodeID: node.id,
            cacheDirectory: cacheDirectory,
            environment: environment,
            homeDirectory: homeDirectory),
            let data = try? Data(contentsOf: url)
        else { return nil }
        return try? RemoteCostNodeFetcher.decodeSnapshots(from: data, node: node)
    }
}

public enum RemoteCostNodeFetcher {
    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private struct RemoteHealthDTO: Decodable {
        let status: String?
        let version: String?
    }

    private struct RemoteErrorDTO: Decodable {
        let message: String?
    }

    private struct RemoteModelBreakdownDTO: Decodable {
        let modelName: String
        let cost: Double?
        let totalTokens: Int?
        let incompleteRequestCount: Int?
    }

    private struct RemoteDailyEntryDTO: Decodable {
        let date: String
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadTokens: Int?
        let cacheCreationTokens: Int?
        let reasoningTokens: Int?
        let totalTokens: Int?
        let requestCount: Int?
        let totalCost: Double?
        let modelsUsed: [String]?
        let modelBreakdowns: [RemoteModelBreakdownDTO]?
        let incompleteRequestCount: Int?
    }

    private struct RemoteCostPayloadDTO: Decodable {
        let provider: String
        let updatedAt: Date?
        let currencyCode: String?
        let sessionTokens: Int?
        let sessionCostUSD: Double?
        let historyDays: Int?
        let historyCoverageIsEstablished: Bool?
        let last30DaysTokens: Int?
        let last30DaysCostUSD: Double?
        let daily: [RemoteDailyEntryDTO]?
        let provenance: String?
        let error: RemoteErrorDTO?
    }

    public static let defaultTimeoutSeconds: TimeInterval = 12

    public static func defaultTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = self.defaultTimeoutSeconds
        configuration.timeoutIntervalForResource = self.defaultTimeoutSeconds
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    public static func fetch(
        node: RemoteCostNodeConfig,
        historyDays: Int,
        forceRefresh: Bool = false,
        useCacheFallback: Bool = true,
        cacheDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil,
        transport: HTTPTransport? = nil) async -> RemoteCostNodeFetchResult
    {
        guard let url = node.costURL(historyDays: historyDays, forceRefresh: forceRefresh) else {
            return RemoteCostNodeFetchResult(node: node, snapshots: [], error: "Invalid URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = self.defaultTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "X-CodexBar-Local-Only")
        if let token = node.trimmedToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let runTransport = transport ?? Self.defaultTransport
        do {
            let (data, response) = try await runTransport(request)
            guard response.statusCode == 200 else {
                let message = response.statusCode == 401
                    ? "Unauthorized (HTTP 401)"
                    : "HTTP \(response.statusCode)"
                return self.fallbackOrError(
                    node: node,
                    error: message,
                    useCacheFallback: useCacheFallback,
                    cacheDirectory: cacheDirectory,
                    environment: environment,
                    homeDirectory: homeDirectory)
            }
            let snapshots = try self.decodeSnapshots(from: data, node: node)
            RemoteCostNodeCache.save(
                data: data,
                forNodeID: node.id,
                cacheDirectory: cacheDirectory,
                environment: environment,
                homeDirectory: homeDirectory)
            return RemoteCostNodeFetchResult(node: node, snapshots: snapshots, fromCache: false, error: nil)
        } catch is CancellationError {
            return RemoteCostNodeFetchResult(node: node, snapshots: [], error: "Cancelled")
        } catch {
            return self.fallbackOrError(
                node: node,
                error: error.localizedDescription,
                useCacheFallback: useCacheFallback,
                cacheDirectory: cacheDirectory,
                environment: environment,
                homeDirectory: homeDirectory)
        }
    }

    public static func fetchAll(
        nodes: [RemoteCostNodeConfig],
        historyDays: Int,
        forceRefresh: Bool = false,
        useCacheFallback: Bool = true,
        cacheDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil,
        transport: HTTPTransport? = nil) async -> [RemoteCostNodeFetchResult]
    {
        let active = nodes.filter { $0.enabled && $0.normalizedBaseURL() != nil }
        guard !active.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, RemoteCostNodeFetchResult).self) { group in
            for (index, node) in active.enumerated() {
                group.addTask {
                    let result = await self.fetch(
                        node: node,
                        historyDays: historyDays,
                        forceRefresh: forceRefresh,
                        useCacheFallback: useCacheFallback,
                        cacheDirectory: cacheDirectory,
                        environment: environment,
                        homeDirectory: homeDirectory,
                        transport: transport)
                    return (index, result)
                }
            }
            var ordered = [RemoteCostNodeFetchResult?](repeating: nil, count: active.count)
            for await (index, result) in group {
                ordered[index] = result
            }
            return ordered.compactMap(\.self)
        }
    }

    public static func testConnection(
        node: RemoteCostNodeConfig,
        transport: HTTPTransport? = nil) async -> RemoteCostNodeTestResult
    {
        guard let healthURL = node.healthURL(),
              let costURL = node.costURL(historyDays: 7, forceRefresh: false)
        else {
            return RemoteCostNodeTestResult(reachable: false, authorized: false, errorMessage: "Invalid URL")
        }
        let runTransport = transport ?? Self.defaultTransport
        var serverVersion: String?
        do {
            var healthRequest = URLRequest(url: healthURL)
            healthRequest.httpMethod = "GET"
            healthRequest.timeoutInterval = self.defaultTimeoutSeconds
            healthRequest.setValue("application/json", forHTTPHeaderField: "Accept")
            let (healthData, healthResponse) = try await runTransport(healthRequest)
            if healthResponse.statusCode == 200,
               let decoded = try? JSONDecoder().decode(RemoteHealthDTO.self, from: healthData)
            {
                serverVersion = decoded.version
            }
        } catch {
            return RemoteCostNodeTestResult(
                reachable: false,
                authorized: false,
                errorMessage: error.localizedDescription)
        }

        do {
            var costRequest = URLRequest(url: costURL)
            costRequest.httpMethod = "GET"
            costRequest.timeoutInterval = self.defaultTimeoutSeconds
            costRequest.setValue("application/json", forHTTPHeaderField: "Accept")
            costRequest.setValue("1", forHTTPHeaderField: "X-CodexBar-Local-Only")
            if let token = node.trimmedToken {
                costRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let (costData, costResponse) = try await runTransport(costRequest)
            if costResponse.statusCode == 401 {
                return RemoteCostNodeTestResult(
                    reachable: true,
                    authorized: false,
                    serverVersion: serverVersion,
                    errorMessage: "Unauthorized (HTTP 401)")
            }
            guard costResponse.statusCode == 200 else {
                return RemoteCostNodeTestResult(
                    reachable: true,
                    authorized: true,
                    serverVersion: serverVersion,
                    errorMessage: "HTTP \(costResponse.statusCode)")
            }
            let snapshots = try self.decodeSnapshots(from: costData, node: node)
            return RemoteCostNodeTestResult(
                reachable: true,
                authorized: true,
                serverVersion: serverVersion,
                providerCount: snapshots.count)
        } catch {
            return RemoteCostNodeTestResult(
                reachable: true,
                authorized: true,
                serverVersion: serverVersion,
                errorMessage: error.localizedDescription)
        }
    }

    public static func decodeSnapshots(
        from data: Data,
        node: RemoteCostNodeConfig) throws -> [RemoteCostProviderSnapshot]
    {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) { return date }
            let basic = ISO8601DateFormatter()
            basic.formatOptions = [.withInternetDateTime]
            if let date = basic.date(from: string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(string)")
        }
        let payloads = try decoder.decode([RemoteCostPayloadDTO].self, from: data)
        let fallbackUpdatedAt = Date()
        return payloads.compactMap { dto -> RemoteCostProviderSnapshot? in
            guard dto.error == nil,
                  let provider = UsageProvider(rawValue: dto.provider)
            else { return nil }
            let dailyEntries = (dto.daily ?? []).map { entry -> CostUsageDailyReport.Entry in
                let breakdowns = entry.modelBreakdowns?.map { breakdown in
                    CostUsageDailyReport.ModelBreakdown(
                        modelName: breakdown.modelName,
                        costUSD: breakdown.cost,
                        totalTokens: breakdown.totalTokens,
                        incompleteRequestCount: breakdown.incompleteRequestCount)
                }
                return CostUsageDailyReport.Entry(
                    date: entry.date,
                    inputTokens: entry.inputTokens,
                    outputTokens: entry.outputTokens,
                    cacheReadTokens: entry.cacheReadTokens,
                    cacheCreationTokens: entry.cacheCreationTokens,
                    reasoningTokens: entry.reasoningTokens,
                    totalTokens: entry.totalTokens,
                    requestCount: entry.requestCount,
                    costUSD: entry.totalCost,
                    modelsUsed: entry.modelsUsed,
                    modelBreakdowns: breakdowns)
            }
            let dailyRequests = dailyEntries.compactMap(\.requestCount)
            let totalRequests = dailyRequests.isEmpty ? nil : CheckedSum.integers(dailyRequests)
            let provenance = dto.provenance.flatMap(CostProvenance.init(rawValue:)) ?? .listPriceEstimate
            let snapshot = CostUsageTokenSnapshot(
                sessionTokens: dto.sessionTokens,
                sessionCostUSD: dto.sessionCostUSD,
                last30DaysTokens: dto.last30DaysTokens,
                last30DaysCostUSD: dto.last30DaysCostUSD,
                last30DaysRequests: totalRequests,
                currencyCode: dto.currencyCode ?? "USD",
                historyDays: max(1, dto.historyDays ?? 30),
                historyCoverageIsEstablished: dto.historyCoverageIsEstablished ?? true,
                costProvenance: provenance,
                daily: dailyEntries,
                updatedAt: dto.updatedAt ?? fallbackUpdatedAt)
            return RemoteCostProviderSnapshot(
                nodeID: node.id,
                nodeName: node.displayName,
                provider: provider,
                snapshot: snapshot)
        }
    }

    private static func fallbackOrError(
        node: RemoteCostNodeConfig,
        error: String,
        useCacheFallback: Bool,
        cacheDirectory: URL?,
        environment: [String: String],
        homeDirectory: URL?) -> RemoteCostNodeFetchResult
    {
        if useCacheFallback,
           let cached = RemoteCostNodeCache.loadSnapshots(
               for: node,
               cacheDirectory: cacheDirectory,
               environment: environment,
               homeDirectory: homeDirectory),
           !cached.isEmpty
        {
            return RemoteCostNodeFetchResult(node: node, snapshots: cached, fromCache: true, error: error)
        }
        return RemoteCostNodeFetchResult(node: node, snapshots: [], fromCache: false, error: error)
    }
}

/// Merges remote host token snapshots into a local provider snapshot (used by `codexbar serve`
/// so `/cost` and `/dashboard/v1/snapshot` expose combined multi-host totals).
public enum RemoteCostSnapshotMerger {
    public static func merge(
        local: CostUsageTokenSnapshot?,
        remote: [CostUsageTokenSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current) -> CostUsageTokenSnapshot?
    {
        let all = ([local].compactMap(\.self)) + remote
        guard !all.isEmpty else { return nil }
        guard !remote.isEmpty else { return local }

        var dailyByDate: [String: CostUsageDailyReport.Entry] = [:]
        for snapshot in all {
            for entry in snapshot.daily {
                let key = String(entry.date.prefix(10))
                if let existing = dailyByDate[key] {
                    dailyByDate[key] = Self.mergeEntry(existing, entry)
                } else {
                    dailyByDate[key] = entry
                }
            }
        }

        let sortedDaily = dailyByDate.values.sorted { $0.date < $1.date }
        let todayKey = CostUsageLocalDay.key(from: now, calendar: calendar)
        let todayEntry = sortedDaily.first { String($0.date.prefix(10)) == todayKey }

        let totalTokensList = sortedDaily.compactMap(\.totalTokens)
        let totalCostsList = sortedDaily.compactMap(\.costUSD)
        let totalRequestsList = sortedDaily.compactMap(\.requestCount)

        let combinedTokens = totalTokensList.isEmpty ? nil : CheckedSum.integers(totalTokensList)
        let combinedCost = totalCostsList.isEmpty ? nil : totalCostsList.reduce(0, +)
        let combinedRequests = totalRequestsList.isEmpty ? nil : CheckedSum.integers(totalRequestsList)

        let primary = local ?? all[0]
        let updatedAt = all.map(\.updatedAt).max() ?? primary.updatedAt
        let historyDays = local?.historyDays ?? all.map(\.historyDays).max() ?? 30
        let coverageEstablished = all.allSatisfy(\.historyCoverageIsEstablished)
        let scanIsPartial = all.contains(where: \.historyScanIsPartial)

        return CostUsageTokenSnapshot(
            sessionTokens: todayEntry?.totalTokens ?? Self.sumOptionalInts(all.map(\.sessionTokens)),
            sessionCostUSD: todayEntry?.costUSD ?? Self.sumOptionalDoubles(all.map(\.sessionCostUSD)),
            sessionRequests: todayEntry?.requestCount ?? Self.sumOptionalInts(all.map(\.sessionRequests)),
            last30DaysTokens: combinedTokens ?? Self.sumOptionalInts(all.map(\.last30DaysTokens)),
            last30DaysCostUSD: combinedCost ?? Self.sumOptionalDoubles(all.map(\.last30DaysCostUSD)),
            last30DaysRequests: combinedRequests ?? Self.sumOptionalInts(all.map(\.last30DaysRequests)),
            currencyCode: primary.currencyCode,
            historyDays: historyDays,
            historyCoverageIsEstablished: coverageEstablished,
            historyScanIsPartial: scanIsPartial,
            historyLabel: local?.historyLabel,
            meteredCostUSD: Self.sumOptionalDoubles(all.map(\.meteredCostUSD)),
            cursorGrokBot: local?.cursorGrokBot,
            costProvenance: primary.costProvenance,
            credentialScopeFingerprint: local?.credentialScopeFingerprint,
            daily: sortedDaily,
            projects: local?.projects ?? [],
            sessions: local?.sessions ?? [],
            detailsAreComplete: local?.detailsAreComplete ?? false,
            hourly: local?.hourly ?? [],
            quotaSlices: local?.quotaSlices ?? [],
            updatedAt: updatedAt)
    }

    private static func mergeEntry(
        _ lhs: CostUsageDailyReport.Entry,
        _ rhs: CostUsageDailyReport.Entry) -> CostUsageDailyReport.Entry
    {
        var breakdownsByModel: [String: CostUsageDailyReport.ModelBreakdown] = [:]
        for item in (lhs.modelBreakdowns ?? []) + (rhs.modelBreakdowns ?? []) {
            if let existing = breakdownsByModel[item.modelName] {
                breakdownsByModel[item.modelName] = CostUsageDailyReport.ModelBreakdown(
                    modelName: item.modelName,
                    costUSD: Self.sumOptionalDoubles([existing.costUSD, item.costUSD]),
                    totalTokens: Self.sumOptionalInts([existing.totalTokens, item.totalTokens]),
                    requestCount: Self.sumOptionalInts([existing.requestCount, item.requestCount]),
                    inputTokens: Self.sumOptionalInts([existing.inputTokens, item.inputTokens]),
                    outputTokens: Self.sumOptionalInts([existing.outputTokens, item.outputTokens]),
                    cacheReadTokens: Self.sumOptionalInts([existing.cacheReadTokens, item.cacheReadTokens]),
                    cacheCreationTokens: Self.sumOptionalInts([existing.cacheCreationTokens, item.cacheCreationTokens]),
                    reasoningTokens: Self.sumOptionalInts([existing.reasoningTokens, item.reasoningTokens]),
                    incompleteRequestCount: Self.sumOptionalInts([
                        existing.incompleteRequestCount,
                        item.incompleteRequestCount,
                    ]))
            } else {
                breakdownsByModel[item.modelName] = item
            }
        }
        let mergedBreakdowns: [CostUsageDailyReport.ModelBreakdown]? = breakdownsByModel.isEmpty
            ? nil
            : CostUsageDailyReport.sortedModelBreakdowns(Array(breakdownsByModel.values))
        let mergedModelsUsed: [String]? = if let mergedBreakdowns {
            mergedBreakdowns.map(\.modelName)
        } else {
            Self.mergeModelNames(lhs.modelsUsed, rhs.modelsUsed)
        }
        return CostUsageDailyReport.Entry(
            date: lhs.date,
            inputTokens: Self.sumOptionalInts([lhs.inputTokens, rhs.inputTokens]),
            outputTokens: Self.sumOptionalInts([lhs.outputTokens, rhs.outputTokens]),
            cacheReadTokens: Self.sumOptionalInts([lhs.cacheReadTokens, rhs.cacheReadTokens]),
            cacheCreationTokens: Self.sumOptionalInts([lhs.cacheCreationTokens, rhs.cacheCreationTokens]),
            reasoningTokens: Self.sumOptionalInts([lhs.reasoningTokens, rhs.reasoningTokens]),
            totalTokens: Self.sumOptionalInts([lhs.totalTokens, rhs.totalTokens]),
            requestCount: Self.sumOptionalInts([lhs.requestCount, rhs.requestCount]),
            costUSD: Self.sumOptionalDoubles([lhs.costUSD, rhs.costUSD]),
            modelsUsed: mergedModelsUsed,
            modelBreakdowns: mergedBreakdowns,
            unpricedRequestCount: Self.sumOptionalInts([lhs.unpricedRequestCount, rhs.unpricedRequestCount]),
            unmeteredRequestCount: Self.sumOptionalInts([lhs.unmeteredRequestCount, rhs.unmeteredRequestCount]),
            estimatedRequestCount: Self.sumOptionalInts([lhs.estimatedRequestCount, rhs.estimatedRequestCount]),
            pricedRequestCount: Self.sumOptionalInts([lhs.pricedRequestCount, rhs.pricedRequestCount]))
    }

    private static func mergeModelNames(_ lhs: [String]?, _ rhs: [String]?) -> [String]? {
        let combined = (lhs ?? []) + (rhs ?? [])
        guard !combined.isEmpty else { return nil }
        var seen: Set<String> = []
        return combined.filter { seen.insert($0).inserted }
    }

    private static func sumOptionalInts(_ values: [Int?]) -> Int? {
        let present = values.compactMap(\.self)
        guard !present.isEmpty else { return nil }
        return CheckedSum.integers(present)
    }

    private static func sumOptionalDoubles(_ values: [Double?]) -> Double? {
        let present = values.compactMap(\.self)
        guard !present.isEmpty else { return nil }
        return present.reduce(0, +)
    }
}
