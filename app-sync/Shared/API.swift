import Foundation
import Security

/// Loose JSON, so the app keeps working when the checker adds or changes fields.
enum JSON: Decodable, Equatable {
    case null
    case bool(Bool)
    case num(Double)
    case str(String)
    case arr([JSON])
    case obj([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .num(n) }
        else if let s = try? c.decode(String.self) { self = .str(s) }
        else if let a = try? c.decode([JSON].self) { self = .arr(a) }
        else { self = .obj(try c.decode([String: JSON].self)) }
    }

    subscript(_ key: String) -> JSON {
        if case .obj(let o) = self { return o[key] ?? .null }
        return .null
    }

    subscript(_ i: Int) -> JSON {
        if case .arr(let a) = self, a.indices.contains(i) { return a[i] }
        return .null
    }

    var string: String {
        switch self {
        case .str(let s): return s
        case .num(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        default: return ""
        }
    }

    var array: [JSON] {
        if case .arr(let a) = self { return a }
        return []
    }

    var bool: Bool {
        switch self {
        case .bool(let b): return b
        case .num(let n): return n != 0
        case .str(let s): return !s.isEmpty
        default: return false
        }
    }

    var int: Int {
        if case .num(let n) = self { return Int(n) }
        return Int(string) ?? 0
    }

    var double: Double {
        if case .num(let n) = self { return n }
        return Double(string) ?? 0
    }

    var isNull: Bool { self == .null }
}

struct APIError: LocalizedError {
    var message: String
    var signedOut = false
    var errorDescription: String? { message }
}

/// Talks to the live checker. The device token lives in the Keychain.
enum LimboAPI {
    static let base = URL(string: "https://web-production-110a6.up.railway.app")!

    static var token: String? { Keychain.read("device-token") }

    static func signOut() {
        Keychain.delete("device-token")
        NotificationCenter.default.post(name: .limboSignedOut, object: nil)
    }

    static func redeem(code: String, device: String) async throws -> JSON {
        let out = try await call("/api/app/redeem", method: "POST", body: ["code": code, "device": device], auth: false)
        let token = out["token"].string
        guard !token.isEmpty else { throw APIError(message: "Sign-in failed. Try again.") }
        Keychain.save("device-token", token)
        return out
    }

    static func get(_ path: String) async throws -> JSON {
        try await call(path)
    }

    static func post(_ path: String, _ body: [String: Any] = [:]) async throws -> JSON {
        try await call(path, method: "POST", body: body)
    }

    static func remove(_ path: String) async throws -> JSON {
        try await call(path, method: "DELETE")
    }

    static func data(_ path: String) async throws -> Data {
        #if DEBUG
        if Demo.on, let d = Demo.frame(path) { return d }
        #endif
        let (data, resp) = try await URLSession.shared.data(for: request(path))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw APIError(message: "Couldn't load that.") }
        return data
    }

    private static func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, auth: Bool = true) -> URLRequest {
        var req = URLRequest(url: URL(string: path, relativeTo: base)!)
        req.httpMethod = method
        req.timeoutInterval = 30
        if auth, let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private static func call(_ path: String, method: String = "GET", body: [String: Any]? = nil, auth: Bool = true) async throws -> JSON {
        #if DEBUG
        if Demo.on {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if let out = Demo.respond(path, method: method) { return out }
            throw APIError(message: "Not in the sample data.")
        }
        #endif
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await URLSession.shared.data(for: request(path, method: method, body: body, auth: auth))
        } catch {
            throw APIError(message: "Can't reach Limbo. Check your connection.")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONDecoder().decode(JSON.self, from: data)) ?? .null
        if status == 401 && auth {
            signOut()
            throw APIError(message: "You've been signed out.", signedOut: true)
        }
        guard (200..<300).contains(status) else {
            let msg = json["error"].string
            throw APIError(message: msg.isEmpty ? "Something went wrong (\(status))." : msg)
        }
        return json
    }
}

extension Notification.Name {
    static let limboSignedOut = Notification.Name("limboSignedOut")
}

enum Keychain {
    private static let service = "com.skyetye.limbo"

    static func read(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func save(_ account: String, _ value: String) {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
