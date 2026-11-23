import Foundation

enum BackendConfig {
    static let convexDeploymentURL: URL? = string("VideroConvexDeploymentURL").flatMap { URL(string: $0) }
    static let convexHttpURL: URL? = string("VideroConvexHttpURL").flatMap { URL(string: $0) }

    private static func string(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty
        else { return nil }
        return value
    }
}
