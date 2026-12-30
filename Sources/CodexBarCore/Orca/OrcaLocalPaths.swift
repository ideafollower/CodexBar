import Foundation

/// Resolves machine-local Orca session/history directories for Antigravity, Codex, and Claude.
/// Never reads credentials, logs, or external account metadata, and stays isolated from the host
/// home directory during test runs unless a synthetic home or XDG config directory is injected.
public enum OrcaLocalPaths {
    private static let maxClaudeScanDepth = 3
    private static let maxClaudeVisitedEntries = 512
    private static let maxT3AntigravitySlots = 256

    private static let skippedClaudeDirectoryNames: Set<String> = [
        "cache",
        "code cache",
        "gpucache",
        "dawnwebgpucache",
        "dawngraphitecache",
        "partitions",
        "session storage",
        "local storage",
        "indexeddb",
        "blob_storage",
        "crashpad",
        "logs",
        "log",
        "agy-sessions",
        "chat-scratch",
        "codex-runtime-home",
        "claude-agent-view",
        "acp-text-task-homes",
        "ai-vault",
        "plugins",
        "plugins-data",
        "dictionaries",
        "shared_proto_db",
        "videodecodestats",
    ]

    public static func dataDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> URL?
    {
        #if os(Linux)
        let isLinux = true
        #else
        let isLinux = false
        #endif
        return self.dataDirectory(
            environment: environment,
            homeDirectory: homeDirectory,
            isLinux: isLinux)
    }

    private static func resolvedHomeDirectory(
        environment: [String: String],
        homeDirectory: URL?) -> (url: URL, isSynthetic: Bool, underTests: Bool)
    {
        let hostHome = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL.resolvingSymlinksInPath().path
        let underTests = TestProcessSafety.isRunning
            || TestProcessSafety.isRunningUnderTests(environment: environment)

        let resolvedHome: URL
        let homeIsSynthetic: Bool
        if let homeDirectory {
            resolvedHome = homeDirectory.standardizedFileURL
            homeIsSynthetic = resolvedHome.resolvingSymlinksInPath().path != hostHome
        } else if let rawHome = environment["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHome.isEmpty,
                  rawHome.hasPrefix("/"),
                  !rawHome.contains("\0")
        {
            resolvedHome = URL(fileURLWithPath: rawHome, isDirectory: true).standardizedFileURL
            homeIsSynthetic = resolvedHome.resolvingSymlinksInPath().path != hostHome
        } else {
            resolvedHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            homeIsSynthetic = false
        }
        return (resolvedHome, homeIsSynthetic, underTests)
    }

    static func dataDirectory(
        environment: [String: String],
        homeDirectory: URL? = nil,
        isLinux: Bool) -> URL?
    {
        let hostHome = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL.resolvingSymlinksInPath().path
        let home = self.resolvedHomeDirectory(environment: environment, homeDirectory: homeDirectory)
        let resolvedHome = home.url
        let homeIsSynthetic = home.isSynthetic
        let underTests = home.underTests

        if isLinux {
            if let rawXDG = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               rawXDG.hasPrefix("/"),
               !rawXDG.contains("\0")
            {
                let xdgURL = URL(fileURLWithPath: rawXDG, isDirectory: true).standardizedFileURL
                let hostDefaultXDG = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".config", isDirectory: true)
                    .standardizedFileURL.resolvingSymlinksInPath().path
                let xdgResolved = xdgURL.resolvingSymlinksInPath().path
                let xdgIsSynthetic = homeIsSynthetic
                    || (xdgResolved != hostDefaultXDG && !xdgResolved.hasPrefix(hostHome + "/"))
                if underTests, !xdgIsSynthetic {
                    return nil
                }
                return xdgURL.appendingPathComponent("orca", isDirectory: true)
            }
            if underTests, !homeIsSynthetic {
                return nil
            }
            return resolvedHome
                .appendingPathComponent(".config", isDirectory: true)
                .appendingPathComponent("orca", isDirectory: true)
        }

        if underTests, !homeIsSynthetic {
            return nil
        }
        return resolvedHome
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("orca", isDirectory: true)
    }

    public static func antigravitySessionsRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> URL?
    {
        self.dataDirectory(environment: environment, homeDirectory: homeDirectory)?
            .appendingPathComponent("agy-sessions", isDirectory: true)
    }

    public static func t3AntigravityProvidersRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil) -> URL?
    {
        let home = self.resolvedHomeDirectory(environment: environment, homeDirectory: homeDirectory)
        if home.underTests, !home.isSynthetic {
            return nil
        }
        // Provider-specific by design: T3 Code stores Antigravity userdata under ~/.t3/userdata/providers/antigravity.
        let providerDirectoryName = "antigravity"
        return home.url
            .appendingPathComponent(".t3", isDirectory: true)
            .appendingPathComponent("userdata", isDirectory: true)
            .appendingPathComponent("providers", isDirectory: true)
            .appendingPathComponent(providerDirectoryName, isDirectory: true)
    }

    public static func t3AntigravityDatabaseRoots(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil,
        fileManager: FileManager = .default) -> [URL]
    {
        guard let root = self.t3AntigravityProvidersRoot(
            environment: environment, homeDirectory: homeDirectory),
            self.isSafeNonSymlinkDirectory(root, fileManager: fileManager)
        else { return [] }

        let children = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles])) ?? []
        let sortedSlots = children
            .sorted { $0.path < $1.path }
            .prefix(self.maxT3AntigravitySlots)

        // Provider-specific by design: T3 Code Antigravity slots hold standard Antigravity conversation layouts.
        let relativeLayouts: [[String]] = [
            ["antigravity-acp", "conversations"],
            ["antigravity-cli", "conversations"],
            ["antigravity", "conversations"],
            ["antigravity"],
            ["conversations"],
        ]

        var results: [URL] = []
        var seen: Set<String> = []
        for slot in sortedSlots {
            let name = slot.lastPathComponent
            guard !name.hasPrefix("."),
                  self.isSafeNonSymlinkDirectory(slot, fileManager: fileManager)
            else { continue }
            for layout in relativeLayouts {
                guard let directory = self.safeDescendantDirectory(
                    from: slot, components: layout, fileManager: fileManager)
                else { continue }
                let standardized = directory.standardizedFileURL
                let canonical = standardized.resolvingSymlinksInPath().path
                if seen.insert(canonical).inserted {
                    results.append(standardized)
                }
            }
        }
        return results
    }

    private static func safeDescendantDirectory(
        from root: URL,
        components: [String],
        fileManager: FileManager) -> URL?
    {
        var current = root
        for component in components {
            current = current.appendingPathComponent(component, isDirectory: true)
            guard self.isSafeNonSymlinkDirectory(current, fileManager: fileManager) else { return nil }
        }
        return current
    }

    public static func codexSessionsRoots(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil,
        fileManager: FileManager = .default) -> [URL]
    {
        guard let orcaRoot = self.dataDirectory(environment: environment, homeDirectory: homeDirectory),
              self.isSafeNonSymlinkDirectory(orcaRoot, fileManager: fileManager)
        else { return [] }

        let runtimeHome = orcaRoot.appendingPathComponent("codex-runtime-home", isDirectory: true)
        guard self.isSafeNonSymlinkDirectory(runtimeHome, fileManager: fileManager) else { return [] }

        var candidateHomes: [URL] = []
        let nestedHome = runtimeHome.appendingPathComponent("home", isDirectory: true)
        if self.isSafeNonSymlinkDirectory(nestedHome, fileManager: fileManager) {
            candidateHomes.append(nestedHome)
        }
        candidateHomes.append(runtimeHome)

        var roots: [URL] = []
        var seen: Set<String> = []
        for home in candidateHomes {
            for component in ["sessions", "archived_sessions"] {
                let directory = home.appendingPathComponent(component, isDirectory: true)
                guard self.isSafeNonSymlinkDirectory(directory, fileManager: fileManager) else { continue }
                let standardized = directory.standardizedFileURL
                let canonical = standardized.resolvingSymlinksInPath().path
                if seen.insert(canonical).inserted {
                    roots.append(standardized)
                }
            }
        }
        return roots
    }

    public static func claudeProjectsRoots(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil,
        fileManager: FileManager = .default) -> [URL]
    {
        guard let orcaRoot = self.dataDirectory(environment: environment, homeDirectory: homeDirectory),
              self.isSafeNonSymlinkDirectory(orcaRoot, fileManager: fileManager)
        else { return [] }

        var results: [URL] = []
        var seen: Set<String> = []
        var visitedEntries = 0
        var queue: [(url: URL, depth: Int)] = [(orcaRoot.standardizedFileURL, 0)]
        var head = 0

        while head < queue.count, visitedEntries < self.maxClaudeVisitedEntries {
            let current = queue[head]
            head += 1
            guard current.depth < self.maxClaudeScanDepth else { continue }

            let children = (try? fileManager.contentsOfDirectory(
                at: current.url,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])) ?? []
            let sortedChildren = children.sorted { $0.path < $1.path }

            for child in sortedChildren {
                visitedEntries += 1
                guard visitedEntries <= self.maxClaudeVisitedEntries else { break }
                let name = child.lastPathComponent
                guard !name.hasPrefix(".") else { continue }
                guard self.isSafeNonSymlinkDirectory(child, fileManager: fileManager) else { continue }
                let lowered = name.lowercased()
                guard !self.skippedClaudeDirectoryNames.contains(lowered) else { continue }

                let standardized = child.standardizedFileURL
                if name == "projects" {
                    let canonical = standardized.resolvingSymlinksInPath().path
                    if seen.insert(canonical).inserted {
                        results.append(standardized)
                    }
                    continue
                }
                if current.depth + 1 < self.maxClaudeScanDepth {
                    queue.append((standardized, current.depth + 1))
                }
            }
        }
        return results
    }

    private static func isSafeNonSymlinkDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true,
              values.isSymbolicLink != true,
              fileManager.isReadableFile(atPath: url.path)
        else { return false }
        return true
    }
}
