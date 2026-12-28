import Foundation

extension ProviderConfig {
    public var claudeAdditionalConfigHomes: [String]? {
        get { self.extensionValue(forKey: "claudeAdditionalConfigHomes") }
        set { self.setExtensionValue(newValue, forKey: "claudeAdditionalConfigHomes") }
    }
}
