import Foundation

extension ClaudeConfigPaths {
    static func appendOrcaAndAdditionalRoots(
        into roots: inout [URL],
        environment: [String: String],
        ownerHome: URL,
        fileManager: FileManager,
        includeOrcaSessions: Bool,
        additionalConfigHomes: [String])
    {
        if includeOrcaSessions {
            roots.append(contentsOf: OrcaLocalPaths.claudeProjectsRoots(
                environment: environment,
                homeDirectory: ownerHome,
                fileManager: fileManager))
        }

        for raw in additionalConfigHomes {
            guard let resolved = self.resolvedAdditionalConfigHome(raw, ownerHome: ownerHome) else { continue }
            var isDirectory: ObjCBool = false
            if resolved.lastPathComponent == "projects",
               fileManager.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
               isDirectory.boolValue
            {
                roots.append(resolved)
            } else {
                roots.append(resolved.appendingPathComponent("projects", isDirectory: true))
            }
        }
    }

    private static func resolvedAdditionalConfigHome(_ raw: String, ownerHome: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        if trimmed == "~" {
            return ownerHome.standardizedFileURL
        }
        if trimmed.hasPrefix("~/") {
            return ownerHome
                .appendingPathComponent(String(trimmed.dropFirst(2)), isDirectory: true)
                .standardizedFileURL
        }
        guard trimmed.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
    }
}
