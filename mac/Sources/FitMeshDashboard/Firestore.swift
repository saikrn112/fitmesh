import Foundation

/// Minimal Firestore REST reader. Authenticates with the operator's own `gcloud` login
/// (project-owner IAM), so it needs no service-account key and no Firebase SDK.
/// Read-only: the dashboard never writes.
typealias Fields = [String: Any]

enum FirestoreError: LocalizedError {
    case token(String)
    case http(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .token(let detail):
            return "Couldn't get a gcloud access token.\n\(detail)\nIf you're signed out, run `gcloud auth login` in Terminal, then refresh (⌘R)."
        case .http(let code, let body):
            return "Firestore returned HTTP \(code).\n\(body)"
        case .badResponse:
            return "Unexpected response from Firestore."
        }
    }
}

struct FirestoreDoc {
    let id: String
    let fields: Fields
}

struct FirestoreClient {
    let project: String
    let token: String

    private var base: String {
        "https://firestore.googleapis.com/v1/projects/\(project)/databases/(default)/documents"
    }

    /// Where gcloud usually lives. GUI apps don't inherit the Terminal PATH, so we look it up
    /// ourselves (or use the path set in Settings) instead of relying on a shell profile.
    static func gcloudPath() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            UserDefaults.standard.string(forKey: "gcloudPath"),
            "/opt/homebrew/bin/gcloud",
            "/usr/local/bin/gcloud",
            "\(home)/google-cloud-sdk/bin/gcloud",
            "/opt/homebrew/share/google-cloud-sdk/bin/gcloud",
            "/usr/local/share/google-cloud-sdk/bin/gcloud",
        ]
        return candidates.compactMap { $0 }.filter { !$0.isEmpty }.first { fm.isExecutableFile(atPath: $0) }
    }

    /// `gcloud auth print-access-token`, run directly (no shell profile) with Homebrew's bin dirs on
    /// PATH so gcloud finds a supported Python rather than macOS's built-in 3.9.
    static func accessToken() async throws -> String {
        guard let gcloud = gcloudPath() else {
            throw FirestoreError.token("gcloud not found. Install it (brew install --cask google-cloud-sdk) or set its path in Settings (⌘,).")
        }
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: gcloud)
            process.arguments = ["auth", "print-access-token"]
            var env = ProcessInfo.processInfo.environment
            let gcloudDir = (gcloud as NSString).deletingLastPathComponent
            env["PATH"] = [gcloudDir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", env["PATH"] ?? ""]
                .filter { !$0.isEmpty }.joined(separator: ":")
            process.environment = env
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            try process.run()
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let token = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0, !token.isEmpty, !token.contains(" ") else {
                throw FirestoreError.token(String(String(decoding: errData, as: UTF8.self).suffix(300)))
            }
            return token
        }.value
    }

    func get(_ path: String, query: String = "") async throws -> Fields? {
        guard let url = URL(string: "\(base)/\(path)\(query)") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(project, forHTTPHeaderField: "x-goog-user-project")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard code == 200 else {
            throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self))
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? Fields else {
            throw FirestoreError.badResponse
        }
        return object
    }

    func document(_ path: String) async throws -> Fields? {
        guard let raw = try await get(path) else { return nil }
        return Self.plainFields(raw["fields"] as? Fields ?? [:])
    }

    func list(_ path: String) async throws -> [FirestoreDoc] {
        var docs: [FirestoreDoc] = []
        var pageToken: String?
        repeat {
            var query = "?pageSize=300"
            if let pageToken {
                query += "&pageToken=" + (pageToken.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pageToken)
            }
            let page = try await get(path, query: query) ?? [:]
            for raw in page["documents"] as? [Fields] ?? [] {
                let name = raw["name"] as? String ?? ""
                docs.append(FirestoreDoc(id: String(name.split(separator: "/").last ?? ""),
                                         fields: Self.plainFields(raw["fields"] as? Fields ?? [:])))
            }
            pageToken = page["nextPageToken"] as? String
        } while pageToken != nil
        return docs
    }

    /// Firestore typed value (`{"integerValue": "5"}`) -> plain Swift value.
    static func plain(_ value: Any) -> Any? {
        guard let typed = value as? Fields else { return nil }
        if let v = typed["stringValue"] as? String { return v }
        if let v = typed["integerValue"] as? String { return Int(v) }
        if let v = typed["booleanValue"] as? Bool { return v }
        if let v = typed["doubleValue"] as? Double { return v }
        if let v = typed["timestampValue"] as? String { return v }
        if let v = typed["arrayValue"] as? Fields { return (v["values"] as? [Any] ?? []).compactMap(plain) }
        if let v = typed["mapValue"] as? Fields { return plainFields(v["fields"] as? Fields ?? [:]) }
        return nil
    }

    static func plainFields(_ fields: Fields) -> Fields { fields.compactMapValues(plain) }
}
