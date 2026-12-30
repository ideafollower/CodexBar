import Foundation

extension CostUsageFetcher {
    static func orcaAntigravityContext(
        _ environment: [String: String],
        _ additionalProfileHomes: [String],
        _ includeOrcaSessions: Bool,
        _ includeT3Sessions: Bool = false) -> AntigravityLocalReader.Context
    {
        AntigravityLocalReader.Context(
            environment: environment,
            additionalProfileHomes: additionalProfileHomes,
            includeOrcaSessions: includeOrcaSessions,
            includeT3Sessions: includeT3Sessions)
    }

    static func orcaAntigravitySessionWindow(
        now: Date,
        historyDays: Int,
        calendar: Calendar) -> ClosedRange<String>
    {
        let period = CostReportingPeriod.rolling(days: historyDays)
        let bounds = period.bounds(now: now, calendar: calendar)
        return CostUsageLocalDay.key(from: bounds.lowerBound, calendar: calendar)
            ... CostUsageLocalDay.key(from: bounds.upperBound, calendar: calendar)
    }

    static func orcaApplyClaudeProjectsRoots(
        into options: inout CostUsageScanner.Options?,
        provider: UsageProvider,
        environment: [String: String],
        includeOrcaSessions: Bool,
        additionalConfigHomes: [String])
    {
        guard self.orcaUsesClaudeProjectsRoots(provider),
              options?.claudeProjectsRoots == nil
        else { return }
        options = options ?? CostUsageScanner.Options()
        options?.claudeProjectsRoots = ClaudeConfigPaths.costProjectsRoots(
            environment: environment,
            includeOrcaSessions: includeOrcaSessions,
            additionalConfigHomes: additionalConfigHomes)
    }

    static func orcaUsesClaudeProjectsRoots(_ provider: UsageProvider) -> Bool {
        // Provider-specific by design: Claude and Vertex AI share the local Claude projects transcript roots.
        provider == .claude || provider == .vertexai
    }

    static func orcaResolvedAdditionalCodexSessionsRoots(
        provider: UsageProvider,
        codexHomePath: String?,
        environment: [String: String],
        includeOrcaSessions: Bool,
        explicitRoots: [URL]) -> [URL]
    {
        if !explicitRoots.isEmpty {
            return explicitRoots
        }
        // Provider-specific by design: only ambient Codex scans opt into Orca's codex-runtime-home roots.
        guard provider == .codex,
              includeOrcaSessions,
              codexHomePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        else { return [] }
        return OrcaLocalPaths.codexSessionsRoots(environment: environment)
    }

    static func orcaExtraCodexHomeSessionIndices(
        sessions: [CostUsageSessionBreakdown],
        sessionsRoots: [URL],
        primaryHome: URL) -> [URL: [Int]]
    {
        let rootHomes: [(rootPath: String, home: URL)] = sessionsRoots.compactMap { root in
            let component = root.lastPathComponent
            guard component == "sessions" || component == "archived_sessions" else { return nil }
            let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
            let home = root.deletingLastPathComponent().standardizedFileURL
            return (resolvedRoot, home)
        }
        guard rootHomes.contains(where: { $0.home != primaryHome }) else { return [:] }
        var grouped: [URL: [Int]] = [:]
        for index in sessions.indices {
            guard let filePath = sessions[index].toolActivitySource?.fileURL
                .standardizedFileURL.resolvingSymlinksInPath().path
            else { continue }
            if let match = rootHomes.first(where: {
                filePath == $0.rootPath || filePath.hasPrefix($0.rootPath + "/")
            }), match.home != primaryHome {
                grouped[match.home, default: []].append(index)
            }
        }
        return grouped
    }

    static func orcaApplyExtraCodexHomeMetadata(
        into sessions: inout [CostUsageSessionBreakdown],
        extraHomeIndices: [URL: [Int]],
        fileManager: FileManager,
        projectMetadataLookup: (URL, Set<String>, Set<String>) -> CodexThreadMetadataReader.ProjectMetadata)
    {
        // Enrich sessions belonging to additional Codex homes (such as Orca's codex-runtime-home)
        // from their own state_<N>.sqlite and session_index.jsonl files.
        for (extraHome, indices) in extraHomeIndices {
            let extraIDs = Set(indices.map { sessions[$0].sessionID })
            let extraIndexed = CodexThreadMetadataReader.indexedThreadNames(
                codexHomeDirectory: extraHome, sessionIDs: extraIDs)
            let extraDB = CodexThreadMetadataReader.databaseURL(
                sqliteHomeDirectory: extraHome, fileManager: fileManager)
            let extraMetadata = CodexThreadMetadataReader(databaseURL: extraDB).metadata(
                for: extraIDs, indexedNames: extraIndexed)
            let extraPaths = Set(indices.compactMap { sessions[$0].workingDirectory })
            let extraProjectMeta = extraPaths.isEmpty
                ? nil
                : projectMetadataLookup(extraDB, extraPaths, [])
            for index in indices {
                let session = sessions[index]
                if let title = extraMetadata[session.sessionID]?.title {
                    sessions[index] = session.withTitle(title)
                }
                if let path = session.workingDirectory,
                   let name = extraProjectMeta?.names[path]
                {
                    sessions[index].projectName = name
                }
            }
        }
    }
}
