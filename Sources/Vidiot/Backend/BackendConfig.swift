import Foundation

enum BackendConfig {
    static let clerkPublishableKey: String? = string("VidiotClerkPublishableKey")
    static let clerkKeychainAccessGroup: String? = string("VidiotClerkKeychainAccessGroup")
    static let convexDeploymentURL: URL? = string("VidiotConvexDeploymentURL").flatMap { URL(string: $0) }
    static let convexHttpURL: URL? = string("VidiotConvexHttpURL").flatMap { URL(string: $0) }

    private static func string(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty
        else { return nil }
        return value
    }
}
