import Foundation
import Testing
@testable import CodexBarCore

struct OrcaLocalPathsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-local-paths-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test
    func `test process safety blocks host home directory without synthetic override`() {
        #expect(OrcaLocalPaths.dataDirectory(environment: [:]) == nil)
        #expect(OrcaLocalPaths.antigravitySessionsRoot(environment: [:]) == nil)
        #expect(OrcaLocalPaths.t3AntigravityProvidersRoot(environment: [:]) == nil)
        #expect(OrcaLocalPaths.t3AntigravityDatabaseRoots(environment: [:]).isEmpty)
        #expect(OrcaLocalPaths.codexSessionsRoots(environment: [:]).isEmpty)
        #expect(OrcaLocalPaths.claudeProjectsRoots(environment: [:]).isEmpty)

        let hostHome = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(OrcaLocalPaths.dataDirectory(environment: ["HOME": hostHome]) == nil)
        #expect(OrcaLocalPaths.dataDirectory(
            environment: [:],
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser) == nil)
    }

    @Test
    func `resolves macOS and Linux paths with synthetic homes and XDG rules`() throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let macDir = OrcaLocalPaths.dataDirectory(
            environment: ["HOME": home.path],
            isLinux: false)
        #expect(macDir?.path == home.appendingPathComponent("Library/Application Support/orca").path)

        let linuxDefault = OrcaLocalPaths.dataDirectory(
            environment: ["HOME": home.path],
            isLinux: true)
        #expect(linuxDefault?.path == home.appendingPathComponent(".config/orca").path)

        let customXDG = home.appendingPathComponent("custom-xdg", isDirectory: true)
        let linuxXDG = OrcaLocalPaths.dataDirectory(
            environment: ["HOME": home.path, "XDG_CONFIG_HOME": customXDG.path],
            isLinux: true)
        #expect(linuxXDG?.path == customXDG.appendingPathComponent("orca").path)

        // Relative XDG_CONFIG_HOME must be ignored in favor of ~/.config/orca.
        let linuxRelativeXDG = OrcaLocalPaths.dataDirectory(
            environment: ["HOME": home.path, "XDG_CONFIG_HOME": "relative/config"],
            isLinux: true)
        #expect(linuxRelativeXDG?.path == home.appendingPathComponent(".config/orca").path)
    }

    @Test
    func `codex sessions roots discover nested and flat runtime homes while rejecting symlinks`() throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path]
        let orcaRoot = try #require(OrcaLocalPaths.dataDirectory(environment: env))
        let runtimeHome = orcaRoot.appendingPathComponent("codex-runtime-home", isDirectory: true)
        let nestedSessions = runtimeHome.appendingPathComponent("home/sessions", isDirectory: true)
        let nestedArchived = runtimeHome.appendingPathComponent("home/archived_sessions", isDirectory: true)
        let flatSessions = runtimeHome.appendingPathComponent("sessions", isDirectory: true)
        for dir in [nestedSessions, nestedArchived, flatSessions] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let roots = OrcaLocalPaths.codexSessionsRoots(environment: env)
        #expect(roots.map(\.path) == [
            nestedSessions.standardizedFileURL.path,
            nestedArchived.standardizedFileURL.path,
            flatSessions.standardizedFileURL.path,
        ])

        // Replace `archived_sessions` with a symlink and verify it is excluded.
        let external = home.appendingPathComponent("external-archived", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: nestedArchived)
        try FileManager.default.createSymbolicLink(at: nestedArchived, withDestinationURL: external)

        let filtered = OrcaLocalPaths.codexSessionsRoots(environment: env)
        #expect(filtered.map(\.path) == [
            nestedSessions.standardizedFileURL.path,
            flatSessions.standardizedFileURL.path,
        ])

        // Symlinked intermediate `codex-runtime-home` rejects all Codex roots.
        let externalRuntime = home.appendingPathComponent("external-runtime", isDirectory: true)
        try FileManager.default.moveItem(at: runtimeHome, to: externalRuntime)
        try FileManager.default.createSymbolicLink(at: runtimeHome, withDestinationURL: externalRuntime)
        #expect(OrcaLocalPaths.codexSessionsRoots(environment: env).isEmpty)
    }

    @Test
    func `claude projects roots obey depth limit skip unrelated directories and reject symlinks`() throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path]
        let orcaRoot = try #require(OrcaLocalPaths.dataDirectory(environment: env))

        let validDepth2 = orcaRoot.appendingPathComponent("claude-runtime/projects", isDirectory: true)
        let validDepth3 = orcaRoot.appendingPathComponent("claude-homes/slot-a/projects", isDirectory: true)
        let tooDeep = orcaRoot.appendingPathComponent("a/b/c/projects", isDirectory: true)
        let skippedAgentView = orcaRoot.appendingPathComponent("claude-agent-view/slot/projects", isDirectory: true)
        let skippedCache = orcaRoot.appendingPathComponent("Cache/projects", isDirectory: true)
        let hiddenDir = orcaRoot.appendingPathComponent(".hidden/projects", isDirectory: true)
        let external = home.appendingPathComponent("external-projects", isDirectory: true)
        for dir in [validDepth2, validDepth3, tooDeep, skippedAgentView, skippedCache, hiddenDir, external] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let linkedParent = orcaRoot.appendingPathComponent("linked-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: linkedParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: linkedParent.appendingPathComponent("projects"),
            withDestinationURL: external)

        let discovered = OrcaLocalPaths.claudeProjectsRoots(environment: env)
        #expect(Set(discovered.map(\.path)) == Set([
            validDepth2.standardizedFileURL.path,
            validDepth3.standardizedFileURL.path,
        ]))
    }

    @Test
    func `t3 antigravity roots discover hashed slots and reject hidden or symlinked paths`() throws {
        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path]
        let t3Root = try #require(OrcaLocalPaths.t3AntigravityProvidersRoot(environment: env))
        #expect(t3Root.path == home.appendingPathComponent(".t3/userdata/providers/antigravity").path)

        let slotA = t3Root.appendingPathComponent("slot-a/antigravity-acp/conversations", isDirectory: true)
        let slotB = t3Root.appendingPathComponent("slot-b/conversations", isDirectory: true)
        let hiddenSlot = t3Root.appendingPathComponent(".hidden/antigravity-acp/conversations", isDirectory: true)
        let external = home.appendingPathComponent("external-conversations", isDirectory: true)
        for dir in [slotA, slotB, hiddenSlot, external] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let linkedSlotParent = t3Root.appendingPathComponent("slot-linked/antigravity-acp", isDirectory: true)
        try FileManager.default.createDirectory(at: linkedSlotParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: linkedSlotParent.appendingPathComponent("conversations"),
            withDestinationURL: external)

        let discovered = OrcaLocalPaths.t3AntigravityDatabaseRoots(environment: env)
        #expect(discovered.map(\.path) == [
            slotA.standardizedFileURL.path,
            slotB.standardizedFileURL.path,
        ])
    }
}
