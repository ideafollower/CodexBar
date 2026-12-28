import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct ClaudeOrcaSessionsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-orca-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private struct TranscriptRow {
        let sessionID: String
        let messageID: String
        let requestID: String
        let inputTokens: Int
        let outputTokens: Int
    }

    private func writeClaudeTranscript(at url: URL, row: TranscriptRow) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let usage = #"{"input_tokens":\#(row.inputTokens),"cache_creation_input_tokens":0,"#
            + #""cache_read_input_tokens":0,"output_tokens":\#(row.outputTokens)}"#
        let message = #"{"id":"\#(row.messageID)","model":"claude-sonnet-4-5-20250929","usage":\#(usage)}"#
        let line = #"{"type":"assistant","sessionId":"\#(row.sessionID)","timestamp":"2026-08-27T10:00:00.000Z","#
            + #""requestId":"\#(row.requestID)","message":\#(message)}"#
        try (line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    @Test
    func `costProjectsRoots combines Orca and additional homes while isolating single account`() throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path]

        let orcaRoot = try #require(OrcaLocalPaths.dataDirectory(environment: env))
        let orcaProjects = orcaRoot.appendingPathComponent("claude-isolated/projects", isDirectory: true)
        let extraConfigHome = home.appendingPathComponent("claude-work", isDirectory: true)
        let extraConfigProjects = extraConfigHome.appendingPathComponent("projects", isDirectory: true)
        let directProjects = home.appendingPathComponent("custom-dir/projects", isDirectory: true)
        let singleAccountDir = home.appendingPathComponent("single-account", isDirectory: true)
        for dir in [orcaProjects, extraConfigProjects, directProjects, singleAccountDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let roots = ClaudeConfigPaths.costProjectsRoots(
            environment: env,
            homeDirectory: home,
            includeOrcaSessions: true,
            additionalConfigHomes: ["~/claude-work", directProjects.path, "relative/ignored", "  "])
        let paths = Set(roots.map(\.path))
        #expect(paths.contains(orcaProjects.standardizedFileURL.path))
        #expect(paths.contains(extraConfigProjects.standardizedFileURL.path))
        #expect(paths.contains(directProjects.standardizedFileURL.path))

        // Explicit single-account directory must exclude Orca and additional config homes.
        let singleRoots = ClaudeConfigPaths.costProjectsRoots(
            accountConfigDirectory: singleAccountDir.path,
            environment: env,
            homeDirectory: home,
            includeOrcaSessions: true,
            additionalConfigHomes: [extraConfigHome.path])
        #expect(singleRoots.map(\.path) == [
            singleAccountDir.appendingPathComponent("projects", isDirectory: true).standardizedFileURL.path,
        ])
    }

    @Test
    func `fetcher merges default Orca and extra Claude homes and deduplicates rows`() async throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path]
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let now = try #require(CostUsageScanner.dateFromTimestamp("2026-08-27T12:00:00Z"))

        let defaultFile = home.appendingPathComponent(".claude/projects/default/s1.jsonl")
        let orcaRoot = try #require(OrcaLocalPaths.dataDirectory(environment: env))
        let orcaFile = orcaRoot.appendingPathComponent("claude-isolated/projects/orca/s2.jsonl")
        let extraHome = home.appendingPathComponent("claude-extra", isDirectory: true)
        let extraFile = extraHome.appendingPathComponent("projects/extra/s3.jsonl")
        let dupFile = extraHome.appendingPathComponent("projects/extra/s1-dup.jsonl")

        try self.writeClaudeTranscript(
            at: defaultFile,
            row: .init(sessionID: "s1", messageID: "m1", requestID: "r1", inputTokens: 100, outputTokens: 20))
        try self.writeClaudeTranscript(
            at: orcaFile,
            row: .init(sessionID: "s2", messageID: "m2", requestID: "r2", inputTokens: 200, outputTokens: 30))
        try self.writeClaudeTranscript(
            at: extraFile,
            row: .init(sessionID: "s3", messageID: "m3", requestID: "r3", inputTokens: 300, outputTokens: 40))
        // Exact duplicate of m1+r1 in extra home must count only once.
        try self.writeClaudeTranscript(
            at: dupFile,
            row: .init(sessionID: "s1", messageID: "m1", requestID: "r1", inputTokens: 100, outputTokens: 20))

        let fetcher = CostUsageFetcher(cacheRoot: home.appendingPathComponent("cache"), calendar: calendar)
        let merged = try await fetcher.loadTokenSnapshot(
            provider: .claude,
            environment: env,
            claudeAdditionalConfigHomes: [extraHome.path],
            includeOrcaSessions: true,
            now: now,
            forceRefresh: true,
            historyDays: 30,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: false)
        #expect(merged.last30DaysTokens == 690)

        let withoutOrca = try await fetcher.loadTokenSnapshot(
            provider: .claude,
            environment: env,
            claudeAdditionalConfigHomes: [],
            includeOrcaSessions: false,
            now: now,
            forceRefresh: true,
            historyDays: 30,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: false)
        #expect(withoutOrca.last30DaysTokens == 120)
    }

    @MainActor
    @Test
    func `Claude settings exposes additional config homes even when claudeSwapEnabled is false`() throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let extraHome = home.appendingPathComponent("claude-work", isDirectory: true)
        try FileManager.default.createDirectory(
            at: extraHome.appendingPathComponent("projects", isDirectory: true),
            withIntermediateDirectories: true)

        let settings = testSettingsStore(
            suiteName: "ClaudeAdditionalHomes-\(UUID().uuidString)",
            userDefaults: InMemoryUserDefaults(),
            config: CodexBarConfig(providers: [ProviderConfig(id: .claude, enabled: true)]))
        #expect(!settings.claudeSwapEnabled)
        settings.claudeAdditionalConfigHomes = ["  \(extraHome.path)  ", extraHome.path, ""]
        #expect(settings.claudeAdditionalConfigHomes == [extraHome.path])

        let store = UsageStore(
            fetcher: UsageFetcher(environment: ["HOME": home.path]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": home.path])
        let context = ProviderSettingsContext(
            provider: .claude,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in },
            runLoginFlow: {})

        let impl = ClaudeProviderImplementation()
        let lists = impl.settingsDirectoryLists(context: context)
        #expect(lists.map(\.id) == ["claude-additional-config-homes"])

        // When claude-swap is enabled, declarations can claim directories covered by claudeAdditionalConfigHomes.
        let scannedRoots = ClaudeConfigPaths.costProjectsRoots(
            environment: ["HOME": home.path],
            includeOrcaSessions: settings.orcaLocalHistoryEnabled,
            additionalConfigHomes: settings.claudeAdditionalConfigHomes)
        let declaration = ClaudeCostDeclaration(accountKey: "acct-1", configDirectories: [extraHome.path])
        #expect(ClaudeCostDeclaration.accepts([declaration], scannedRoots: scannedRoots))
    }
}
