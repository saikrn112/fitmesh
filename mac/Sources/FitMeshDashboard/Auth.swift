import AppKit
import CryptoKit
import Foundation
import Network
import Security

/// Self-contained operator sign-in, no SDKs:
/// 1. Google OAuth for installed apps: system browser + loopback redirect (127.0.0.1) + PKCE.
/// 2. Exchange the Google ID token for a Firebase session (Identity Toolkit REST).
/// 3. Keep the Firebase refresh token in the Keychain; mint short-lived ID tokens as needed.
/// Firestore requests then run through the security rules as this user (ADMIN_UID).
struct AppConfig {
    let projectId: String
    let apiKey: String
    let oauthClientId: String
    let oauthClientSecret: String

    static func load() -> AppConfig? {
        let info = Bundle.main.infoDictionary ?? [:]
        func value(_ key: String) -> String? {
            let s = (info[key] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            return s.isEmpty ? nil : s
        }
        guard let project = UserDefaults.standard.string(forKey: "projectId").flatMap({ $0.isEmpty ? nil : $0 }) ?? value("FitMeshProjectID"),
              let apiKey = value("FitMeshAPIKey"), let clientId = value("FitMeshOAuthClientID"),
              let secret = value("FitMeshOAuthClientSecret") else { return nil }
        return AppConfig(projectId: project, apiKey: apiKey, oauthClientId: clientId, oauthClientSecret: secret)
    }
}

struct Session {
    let uid: String
    let email: String?
    let idToken: String
    let expires: Date
}

enum AuthError: LocalizedError {
    case cancelled, timedOut, http(String), badResponse, notConfigured
    var errorDescription: String? {
        switch self {
        case .cancelled: "Sign-in was cancelled."
        case .timedOut: "Sign-in timed out. Try again."
        case .http(let m): m
        case .badResponse: "Unexpected response during sign-in."
        case .notConfigured: "This build has no sign-in configuration (see mac/config.example.json)."
        }
    }
}

enum Keychain {
    private static let service = "org.fitmesh.dashboard"
    static func save(_ value: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
    static func read(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    static func delete(account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }
}

actor AuthService {
    let config: AppConfig
    private var session: Session?
    init(config: AppConfig) { self.config = config }

    var hasStoredLogin: Bool { Keychain.read(account: "refreshToken") != nil }

    func signOut() {
        session = nil
        Keychain.delete(account: "refreshToken")
        Keychain.delete(account: "email")
    }

    /// A valid Firebase ID token, refreshing from the Keychain when needed. Nil = must sign in.
    func currentSession() async throws -> Session? {
        if let s = session, s.expires.timeIntervalSinceNow > 120 { return s }
        guard let refresh = Keychain.read(account: "refreshToken") else { return nil }
        let json = try await postForm("https://securetoken.googleapis.com/v1/token?key=\(config.apiKey)",
                                      ["grant_type": "refresh_token", "refresh_token": refresh])
        guard let id = json["id_token"] as? String, let uid = json["user_id"] as? String else { throw AuthError.badResponse }
        if let newRefresh = json["refresh_token"] as? String { Keychain.save(newRefresh, account: "refreshToken") }
        let s = Session(uid: uid, email: Keychain.read(account: "email"), idToken: id,
                        expires: Date().addingTimeInterval(Double(json["expires_in"] as? String ?? "3600") ?? 3600))
        session = s
        return s
    }

    /// Full interactive sign-in through the system browser.
    func signIn() async throws -> Session {
        let verifier = Self.randomURLSafe(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomURLSafe(16)
        let receiver = LoopbackReceiver()
        let port = try await receiver.start()
        let redirect = "http://127.0.0.1:\(port)"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: config.oauthClientId), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: "openid email profile"),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "prompt", value: "select_account"),
        ]
        let authURL = c.url!
        await MainActor.run { _ = NSWorkspace.shared.open(authURL) }
        let params = try await receiver.waitForRedirect(timeout: 300)
        guard params["state"] == state else { throw AuthError.http("Sign-in response didn't match (state).") }
        if let err = params["error"] { throw err == "access_denied" ? AuthError.cancelled : AuthError.http("Google sign-in error: \(err)") }
        guard let code = params["code"] else { throw AuthError.badResponse }

        let google = try await postForm("https://oauth2.googleapis.com/token", [
            "client_id": config.oauthClientId, "client_secret": config.oauthClientSecret, "code": code,
            "code_verifier": verifier, "redirect_uri": redirect, "grant_type": "authorization_code"])
        guard let googleIdToken = google["id_token"] as? String else { throw AuthError.badResponse }

        let fb = try await postJSON("https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=\(config.apiKey)", [
            "postBody": "id_token=\(googleIdToken)&providerId=google.com",
            "requestUri": "http://localhost", "returnSecureToken": true])
        guard let idToken = fb["idToken"] as? String, let refresh = fb["refreshToken"] as? String,
              let uid = fb["localId"] as? String else { throw AuthError.badResponse }
        let email = fb["email"] as? String
        Keychain.save(refresh, account: "refreshToken")
        if let email { Keychain.save(email, account: "email") }
        let s = Session(uid: uid, email: email, idToken: idToken,
                        expires: Date().addingTimeInterval(Double(fb["expiresIn"] as? String ?? "3600") ?? 3600))
        session = s
        return s
    }

    // MARK: HTTP helpers

    private func postForm(_ url: String, _ fields: [String: String]) async throws -> Fields {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        req.httpBody = fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
            .joined(separator: "&").data(using: .utf8)
        return try await send(req)
    }

    private func postJSON(_ url: String, _ body: Fields) async throws -> Fields {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(req)
    }

    private func send(_ req: URLRequest) async throws -> Fields {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? Fields ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            let msg = ((json["error"] as? Fields)?["message"] as? String) ?? (json["error_description"] as? String)
                ?? (json["error"] as? String) ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"
            if msg.contains("TOKEN_EXPIRED") || msg.contains("INVALID_REFRESH_TOKEN") || msg.contains("USER_DISABLED") {
                Keychain.delete(account: "refreshToken")
            }
            throw AuthError.http("Sign-in failed: \(msg)")
        }
        return json
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// One-shot HTTP listener on 127.0.0.1 for the OAuth redirect.
final class LoopbackReceiver: @unchecked Sendable {
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var early: Result<[String: String], Error>? // redirect that arrived before waitForRedirect
    private let queue = DispatchQueue(label: "fitmesh.oauth.loopback")

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            final class Once: @unchecked Sendable { var done = false } // only touched on `queue`
            let once = Once()
            listener.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready: once.done = true; cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let e): once.done = true; cont.resume(throwing: e)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.start(queue: queue)
        }
    }

    func waitForRedirect(timeout: TimeInterval) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                if let early = self.early { self.early = nil; cont.resume(with: early); return }
                self.continuation = cont
                self.queue.asyncAfter(deadline: .now() + timeout) { self.finish(.failure(AuthError.timedOut)) }
            }
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let items = URLComponents(string: "http://127.0.0.1\(target)")?.queryItems ?? []
            let params = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            guard !params.isEmpty else { // e.g. /favicon.ico
                conn.send(content: "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".data(using: .utf8),
                          completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let ok = params["code"] != nil
            let body = """
            <!doctype html><meta charset="utf-8"><title>FitMesh</title>
            <body style="font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh;color:#333">
            <div style="text-align:center"><h2>\(ok ? "Signed in to FitMesh" : "Sign-in didn't complete")</h2>
            <p>You can close this tab and return to the app.</p></div>
            """
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
            self.finish(.success(params))
        }
    }

    private func finish(_ result: Result<[String: String], Error>) {
        guard let c = continuation else { if early == nil { early = result }; return }
        continuation = nil
        listener?.cancel()
        c.resume(with: result)
    }
}
