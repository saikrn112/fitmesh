import Foundation
import Observation

@MainActor
@Observable
final class Store {
    enum Access { case unconfigured, needsSignIn, signingIn, ready, notAdmin }

    var devices: [DeviceData] = []
    var pending: [String] = []
    var error: String?
    var loading = false
    var pulledAt: Date?
    var access: Access
    var account: Session?

    let config: AppConfig?
    private let auth: AuthService?

    var projectId: String { config?.projectId ?? "" }

    init() {
        config = AppConfig.load()
        auth = config.map(AuthService.init(config:))
        access = config == nil ? .unconfigured : .ready
    }

    func signIn() async {
        guard let auth else { return }
        access = .signingIn
        error = nil
        do {
            account = try await auth.signIn()
            access = .ready
            await refresh()
        } catch {
            self.error = error.localizedDescription
            access = .needsSignIn
        }
    }

    func signOut() async {
        await auth?.signOut()
        account = nil
        devices = []
        pending = []
        pulledAt = nil
        access = config == nil ? .unconfigured : .needsSignIn
    }

    func refresh() async {
        guard let auth, let config else { access = .unconfigured; return }
        guard access != .signingIn else { return }
        loading = true
        defer { loading = false }
        do {
            guard let session = try await auth.currentSession() else { access = .needsSignIn; return }
            account = session
            let client = FirestoreClient(project: config.projectId, token: session.idToken)
            var loaded: [DeviceData] = []
            for doc in try await client.list("devices") {
                let uid = doc.id
                async let status = client.document("devices/\(uid)/status/current")
                async let steps = client.list("devices/\(uid)/steps")
                async let sleep = client.list("devices/\(uid)/sleep")
                let stepDays: [StepDay] = try await steps.compactMap { d in
                    guard let date = d.fields["date"] as? String, let day = ISO.day.date(from: date),
                          let count = d.fields["count"] as? Int else { return nil }
                    return StepDay(date: date, day: day, count: count, zone: d.fields["zone"] as? String ?? "",
                                   fetchedAt: ISO.date(d.fields["fetchedAt"]))
                }.sorted { $0.date < $1.date }
                let nights = try await sleep.compactMap { Night(id: $0.id, $0.fields) }.sorted { $0.end > $1.end }
                loaded.append(DeviceData(
                    id: uid,
                    label: doc.fields["label"] as? String ?? "Unlabelled",
                    enabled: doc.fields["enabled"] as? Bool ?? false,
                    metrics: doc.fields["metrics"] as? [String] ?? [],
                    status: DeviceStatus(try await status ?? [:]),
                    steps: stepDays,
                    nights: nights))
            }
            let approved = Set(loaded.map(\.id))
            pending = try await client.list("enrollments").map(\.id).filter { !approved.contains($0) }
            devices = loaded.sorted { $0.label < $1.label }
            pulledAt = Date()
            access = .ready
            error = nil
        } catch FirestoreError.denied {
            access = .notAdmin
            devices = []
            pending = []
        } catch {
            self.error = error.localizedDescription
        }
    }
}
