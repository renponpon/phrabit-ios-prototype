import Foundation

public struct CaptureAuthConfiguration: Sendable {
    public let apiOrigin: URL
    public let projectURL: URL
    public let publishableKey: String
    public static let callbackURL = URL(string: "com.phrabit.app://auth/callback")!
    public var environmentID: String { projectURL.absoluteString + "|" + apiOrigin.absoluteString }

    public init(apiOrigin: URL, projectURL: URL, publishableKey: String) throws {
        for origin in [apiOrigin, projectURL] {
            guard origin.scheme == "https", origin.host != nil, origin.user == nil, origin.password == nil,
                  origin.query == nil, origin.fragment == nil, origin.path.isEmpty || origin.path == "/" else { throw CaptureAccessError.configuration }
        }
        guard !publishableKey.isEmpty, publishableKey.count <= 4096, !publishableKey.contains(where: { $0.isWhitespace }) else { throw CaptureAccessError.configuration }
        if !publishableKey.hasPrefix("sb_publishable_") {
            let components = publishableKey.split(separator: ".")
            guard components.count == 3 else { throw CaptureAccessError.configuration }
            var payload = String(components[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            guard let data = Data(base64Encoded: payload), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["role"] as? String == "anon" else { throw CaptureAccessError.configuration }
        }
        self.apiOrigin = apiOrigin
        self.projectURL = projectURL
        self.publishableKey = publishableKey
    }

    public enum CallbackFailure: String, Error {
        case callbackOrigin, callbackFragment, callbackProvider, callbackQuery, callbackCode
    }

    public static func checkCallback(_ url: URL) -> Result<String, CallbackFailure> {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == callbackURL.scheme,
              parts.percentEncodedHost?.lowercased() == callbackURL.host,
              parts.percentEncodedPath == callbackURL.path,
              parts.user == nil, parts.password == nil, parts.port == nil else {
            return .failure(.callbackOrigin)
        }
        guard (parts.percentEncodedFragment ?? "").isEmpty else { return .failure(.callbackFragment) }
        let items = parts.queryItems ?? []
        if items.contains(where: { $0.name == "error" || $0.name == "error_code" }) {
            return .failure(.callbackProvider)
        }
        guard items.count == 1, items[0].name == "code" else { return .failure(.callbackQuery) }
        guard let code = items[0].value, !code.isEmpty, code.count <= 2048,
              !code.contains(where: { $0.isWhitespace }),
              code.rangeOfCharacter(from: .controlCharacters) == nil else { return .failure(.callbackCode) }
        return .success(code)
    }

    public static func authorizationCode(from url: URL) throws -> String {
        guard case .success(let code) = checkCallback(url) else { throw CaptureAccessError.callback }
        return code
    }
}
