import Foundation
import Observation

@MainActor
@Observable
final class Store {
    var devices: [DeviceData] = []
    var pending: [String] = []
    var error: String?
    var loading = false
    var pulledAt: Date?

    /// Firebase project id. Baked into Info.plist at build time from android/app/google-services.json;
    /// can be overridden in Settings (stored in UserDefaults).
    var projectId: String = UserDefaults.standard.string(forKey: "projectId")
        ?? (Bundle.main.object(forInfoDictionaryKey: "FitMeshProjectID") as? String) ?? ""

    func refresh() async {
        let project = projectId.trimmingCharacters(in: .whitespaces)
        guard !project.isEmpty else { error = "Set the Firebase project ID in Settings (⌘,)."; return }
        UserDefaults.standard.set(project, forKey: "projectId")
        loading = true
        defer { loading = false }
        do {
            let client = FirestoreClient(project: project, token: try await FirestoreClient.accessToken())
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
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
