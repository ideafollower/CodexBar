import Foundation

extension CodexLocalProjectUsageIndexer {
    static func appendAdditionalRootsSignature(
        to base: String,
        options: CostUsageScanner.Options) -> String
    {
        guard !options.additionalCodexSessionsRoots.isEmpty else { return base }
        let extraRoots = Set(options.additionalCodexSessionsRoots.map {
            CostUsageScanner.codexPathKey($0.standardizedFileURL.resolvingSymlinksInPath())
        }).sorted().joined(separator: "\0")
        return "\(base)|additionalRoots=\(extraRoots)"
    }
}
