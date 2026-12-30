import Foundation

/// Minimal Firestore REST reader. Authenticates with the operator's Firebase ID token (see Auth.swift),
/// so every request is checked by the security rules (ADMIN_UID). No SDK, no service-account key.
/// Writes are limited to approving a phone (creating devices/{uid}), which the rules allow only the admin.
typealias Fields = [String: Any]

enum FirestoreError: LocalizedError {
    case denied
    case http(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .denied:
            return "This account isn't allowed to read FitMesh data."
        case .http(429, _):
            return "Firebase's free daily limit was reached. It resets at midnight Pacific time; phones catch up automatically afterwards."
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

    func get(_ path: String, query: String = "") async throws -> Fields? {
        guard let url = URL(string: "\(base)/\(path)\(query)") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        if code == 403 || code == 401 { throw FirestoreError.denied }
        guard code == 200 else {
            throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self))
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? Fields else {
            throw FirestoreError.badResponse
        }
        return object
    }

    /// Approve a phone: create devices/{uid} = {enabled: true, metrics, label}. Fails if it already exists.
    /// Replace devices/{uid}.metrics (admin only), e.g. to turn on the optional 'heart' metric.
    func setMetrics(uid: String, metrics: [String]) async throws {
        try await patch("devices/\(uid)?updateMask.fieldPaths=metrics",
                        ["metrics": ["arrayValue": ["values": metrics.map { ["stringValue": $0] }]]])
    }

    private func patch(_ pathAndQuery: String, _ fields: Fields) async throws {
        guard let url = URL(string: "\(base)/\(pathAndQuery)") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["fields": fields])
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 403 || code == 401 { throw FirestoreError.denied }
        guard code == 200 else { throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self)) }
    }

    func approveDevice(uid: String, label: String, metrics: [String] = ["steps", "sleep", "heart"]) async throws {
        guard let url = URL(string: "\(base)/devices?documentId=\(uid)") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: Fields = ["fields": [
            "enabled": ["booleanValue": true],
            "metrics": ["arrayValue": ["values": metrics.map { ["stringValue": $0] }]],
            "label": ["stringValue": label],
        ]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 403 || code == 401 { throw FirestoreError.denied }
        guard code == 200 else { throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self)) }
    }

    /// Overwrite one document with typed fields (rules decide who may). Used for checklist plans and bloodwork.
    func setDocument(_ path: String, typed fields: Fields) async throws {
        guard let url = URL(string: "\(base)/\(path)") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["fields": fields])
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 403 || code == 401 { throw FirestoreError.denied }
        guard code == 200 else { throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self)) }
    }

    func deleteDocument(_ path: String) async throws {
        guard let url = URL(string: "\(base)/\(path)") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 403 || code == 401 { throw FirestoreError.denied }
        guard code == 200 else { throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self)) }
    }

    /// Structured query on a subcollection, e.g. steps where date >= X, or fetchedAt > T.
    /// Billed per returned document (minimum one read), so the dashboard asks only for what changed.
    func query(parent: String, collection: String, field: String, op: String, value: Fields) async throws -> [FirestoreDoc] {
        try await run(parent: parent, collection: collection,
                      filter: ["fieldFilter": ["field": ["fieldPath": field], "op": op, "value": value]])
    }

    private func run(parent: String, collection: String, filter: Fields) async throws -> [FirestoreDoc] {
        guard let url = URL(string: "\(base)/\(parent):runQuery") else { throw FirestoreError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": [
            "from": [["collectionId": collection]],
            "where": filter,
        ]])
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 403 || code == 401 { throw FirestoreError.denied }
        guard code == 200 else { throw FirestoreError.http(code, String(decoding: data.prefix(400), as: UTF8.self)) }
        let rows = (try JSONSerialization.jsonObject(with: data) as? [Fields]) ?? []
        return rows.compactMap { row in
            guard let doc = row["document"] as? Fields, let name = doc["name"] as? String else { return nil }
            return FirestoreDoc(id: String(name.split(separator: "/").last ?? ""),
                                fields: Self.plainFields(doc["fields"] as? Fields ?? [:]))
        }
    }

    /// Range query on one field: lower <= field < upper.
    func queryRange(parent: String, collection: String, field: String, lower: Fields, upper: Fields) async throws -> [FirestoreDoc] {
        try await run(parent: parent, collection: collection, filter: ["compositeFilter": ["op": "AND", "filters": [
            ["fieldFilter": ["field": ["fieldPath": field], "op": "GREATER_THAN_OR_EQUAL", "value": lower]],
            ["fieldFilter": ["field": ["fieldPath": field], "op": "LESS_THAN", "value": upper]],
        ]]])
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
