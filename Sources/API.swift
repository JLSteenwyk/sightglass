import Foundation
import Security

// For what no command-line tool reports: OpenRouter's balance and Nexus's reset times. Both need a key,
// so nothing here runs until the user adds one or turns that on.

/// Keys the user typed in, kept in their Keychain.
enum KeyStore {
    static var service = Bundle.main.bundleIdentifier ?? "com.jlsteenwyk.sightglass"
    private static let lock = NSLock()
    /// macOS can ask before each read after the app is updated, so read once per launch.
    private static var known: [ProviderID: String] = [:]

    struct Failure: Error {}

    private static func query(_ id: ProviderID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.rawValue]
    }

    /// nil when there's no key. Throws when there is one but macOS won't hand it over.
    static func read(_ id: ProviderID) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        if let key = known[id] { return key }
        var found: CFTypeRef?
        let result = SecItemCopyMatching(query(id).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = found as? Data else { throw Failure() }
        known[id] = String(decoding: data, as: UTF8.self)
        return known[id]
    }

    static func save(_ key: String, for id: ProviderID) throws {
        try remove(id)
        lock.lock(); defer { lock.unlock() }
        let item = query(id).merging([kSecValueData: Data(key.utf8), kSecAttrLabel: "\(appName): \(id.name) key"]) { $1 }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure() }
        known[id] = key
    }

    static func remove(_ id: ProviderID) throws {
        lock.lock(); defer { lock.unlock() }
        known[id] = nil
        guard [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(id) as CFDictionary)) else { throw Failure() }
    }
}

enum API {
    /// Off unless the user turns it on.
    static let nexusResetsKey = "nexusResetTimes"

    static var session: URLSession = makeSession()

    static func makeSession(protocols: [AnyClass] = []) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// A key only ever goes to the address it was meant for.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    struct Reply {
        var code: Int
        var body: JSONObject
    }

    /// Blocks; call off the main thread. nil when there was no answer.
    private static func get(_ address: String, key: String) -> Reply? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0), body = LockedData()
        var code: Int?
        session.dataTask(with: request) { data, response, _ in
            if let data { body.append(data) }
            code = (response as? HTTPURLResponse)?.statusCode
            done.signal()
        }.resume()
        done.wait()
        return code.map { Reply(code: $0, body: parseJSONObject(String(decoding: body.value, as: UTF8.self)) ?? [:]) }
    }

    static func openRouter(key: String) -> ProviderStatus {
        let reply = get("https://openrouter.ai/api/v1/credits", key: key)
        return OpenRouterParser.status(code: reply?.code, body: reply?.body ?? [:])
    }

    /// The reply Nexus's own tool gets, before it drops the reset times. `account` and `email` come from `nexus status`.
    static func nexusUsage(key: String, account: String, email: String) -> JSONObject? {
        func encoded(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: .init(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"))!
        }
        let base = "https://api.fireworks.ai/v1"
        let filter = encoded("email=\"\(email)\"")
        guard let users = get("\(base)/accounts/\(encoded(account))/users?filter=\(filter)&pageSize=2", key: key)?.body["users"] as? [JSONObject],
              users.count == 1, let name = users[0]["name"] as? String,
              let user = name.wholeMatch(of: #/accounts/([^/\s]+)/users/([^/\s]+)/#),
              let reply = get("\(base)/accounts/\(encoded(String(user.1)))/users/\(encoded(String(user.2)))/nexusPlanUsage", key: key),
              reply.code == 200 else { return nil }
        return reply.body
    }
}
