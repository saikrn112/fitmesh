import Foundation
import Observation
import UserNotifications

@MainActor
@Observable
final class Store {
    enum Access { case unconfigured, needsSignIn, signingIn, ready, notAdmin }

    var devices: [DeviceData] = []
    /// Devices hidden from the dashboard on this Mac (still approved and syncing; reversible).
    var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hiddenDevices") ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden), forKey: "hiddenDevices") }
    }
    /// Checklist per device: the organizer's plan, and ticks by phone-local day ("yyyy-MM-dd" → key → when).
    var plans: [String: [PlanItem]] = [:]
    var checks: [String: [String: [String: Date]]] = [:]
    private var checksCursor: [String: Date] = [:]
    /// Heart rate per device: 5-minute averages, sorted by time.
    var heart: [String: [HeartPoint]] = [:]
    private var heartDays: [String: [String: [HeartPoint]]] = [:]
    private var heartCursor: [String: Date] = [:]
    private var heartLoadedUpload: [String: Date] = [:]
    /// Bloodwork per device (missing = not loaded yet). Written only from this app.
    var labs: [String: LabHistory] = [:]
    var labsDenied = false   // the published rules don't cover bloodwork yet
    var labsError: String?
    var visibleDevices: [DeviceData] { devices.filter { !hidden.contains($0.id) } }
    var hiddenDevices: [DeviceData] { devices.filter { hidden.contains($0.id) } }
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

    /// Approve a waiting phone (admin only, enforced by the rules), then reload.
    func approve(uid: String, label: String) async -> String? {
        guard let auth, let config else { return "Not configured" }
        do {
            guard let session = try await auth.currentSession() else { access = .needsSignIn; return "Please sign in again" }
            try await FirestoreClient(project: config.projectId, token: session.idToken)
                .approveDevice(uid: uid, label: label.trimmingCharacters(in: .whitespaces))
            await refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Plan: on first load / full refresh only (it changes only when we save it). Ticks: whatever
    /// changed since the last look (one small query per device per refresh).
    private func loadChecklist(client: FirestoreClient, uid: String, full: Bool) async {
        let parent = "devices/\(uid)"
        do {
            if full || plans[uid] == nil {
                let f = try await client.document("\(parent)/plan/current") ?? [:]
                plans[uid] = (f["items"] as? [Any] ?? []).compactMap { PlanItem(plain: $0) }
            }
            if full { checksCursor[uid] = nil }
            let docs: [FirestoreDoc]
            if let since = checksCursor[uid] {
                docs = try await client.query(parent: parent, collection: "checks", field: "updatedAt", op: "GREATER_THAN",
                                              value: ["timestampValue": Self.isoFrac.string(from: since)])
            } else {
                let cutoff = Calendar.current.date(byAdding: .day, value: -Self.initialDays, to: Date())!
                docs = try await client.query(parent: parent, collection: "checks", field: "date", op: "GREATER_THAN_OR_EQUAL",
                                              value: ["stringValue": ISO.day.string(from: cutoff)])
                checksCursor[uid] = Date(timeIntervalSince1970: 0)
            }
            var byDay = checks[uid] ?? [:]
            for d in docs {
                guard let date = d.fields["date"] as? String else { continue }
                let done = (d.fields["done"] as? Fields ?? [:]).compactMapValues { ISO.date($0) ?? ISO.offset.date(from: $0 as? String ?? "") }
                byDay[date] = done
                if let u = ISO.date(d.fields["updatedAt"]), u > (checksCursor[uid] ?? .distantPast) { checksCursor[uid] = u }
            }
            checks[uid] = byDay
        } catch {
            // Checklist is secondary; never block the dashboard on it.
        }
    }

    /// Heart rate: turns the optional metric on for approved phones once, then loads day docs
    /// (first load: recent window; afterwards only docs changed since, after a new upload).
    private func loadHeart(client: FirestoreClient, device d: DeviceData, full: Bool) async {
        let parent = "devices/\(d.id)"
        do {
            if d.enabled, !d.metrics.contains("heart") {
                try await client.setMetrics(uid: d.id, metrics: d.metrics + ["heart"])
            }
            if full { heartCursor[d.id] = nil; heartLoadedUpload[d.id] = nil }
            if let up = d.status.lastSuccessfulUpload, let seen = heartLoadedUpload[d.id], up <= seen { return }
            let docs: [FirestoreDoc]
            if let since = heartCursor[d.id] {
                docs = try await client.query(parent: parent, collection: "heart", field: "fetchedAt", op: "GREATER_THAN",
                                              value: ["timestampValue": Self.isoFrac.string(from: since)])
            } else {
                let cutoff = Calendar.current.date(byAdding: .day, value: -Self.initialDays, to: Date())!
                docs = try await client.query(parent: parent, collection: "heart", field: "date", op: "GREATER_THAN_OR_EQUAL",
                                              value: ["stringValue": ISO.day.string(from: cutoff)])
                heartCursor[d.id] = Date(timeIntervalSince1970: 0)
            }
            heartLoadedUpload[d.id] = d.status.lastSuccessfulUpload
            guard !docs.isEmpty else { return }
            var days = heartDays[d.id] ?? [:]
            for doc in docs {
                guard let date = doc.fields["date"] as? String, let start = ISO.date(doc.fields["start"]) else { continue }
                let step = Double(doc.fields["step"] as? Int ?? 5) * 60
                let bpm = (doc.fields["bpm"] as? [Any] ?? []).map { $0 as? Int ?? 0 }
                days[date] = bpm.enumerated().compactMap { i, v in
                    v > 0 ? HeartPoint(time: start.addingTimeInterval(Double(i) * step + step / 2), bpm: v) : nil
                }
                if let f = ISO.date(doc.fields["fetchedAt"]), f > (heartCursor[d.id] ?? .distantPast) { heartCursor[d.id] = f }
            }
            heartDays[d.id] = days
            heart[d.id] = days.values.flatMap { $0 }.sorted { $0.time < $1.time }
        } catch {
            // Optional data; never block the dashboard on it.
        }
    }

    /// Save a person's checklist; their phone picks it up within ~30 min (or when the app opens).
    func savePlan(uid: String, items: [PlanItem]) async -> String? {
        guard let auth, let config else { return "Not configured" }
        do {
            guard let session = try await auth.currentSession() else { access = .needsSignIn; return "Please sign in again" }
            try await FirestoreClient(project: config.projectId, token: session.idToken).setDocument(
                "devices/\(uid)/plan/current",
                typed: ["items": ["arrayValue": ["values": items.map(\.typed)]],
                        "updatedAt": ["timestampValue": Self.isoFrac.string(from: Date())]])
            plans[uid] = items
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Bloodwork changes only when it's saved here, so load it once and again on a full refresh.
    private func loadLabs(client: FirestoreClient, uid: String, full: Bool) async {
        guard full || labs[uid] == nil else { return }
        do {
            let docs = try await client.list("devices/\(uid)/labs")
            labs[uid] = LabHistory(sex: docs.compactMap { $0.fields["sex"] as? String }.last ?? "",
                                   reports: docs.compactMap(LabReport.init).sorted { $0.date < $1.date })
            labsDenied = false
            labsError = nil
        } catch FirestoreError.denied {
            labsDenied = true
        } catch {
            // Secondary data: the bloodwork page says so; the rest of the dashboard carries on.
            if !Self.isCancellation(error) { labsError = error.localizedDescription }
        }
    }

    /// Save an imported file, one document per report; a report with the same date is replaced.
    func saveLabs(uid: String, file: LabImport) async -> String? {
        guard let auth, let config else { return "Not configured" }
        do {
            guard let session = try await auth.currentSession() else { access = .needsSignIn; return "Please sign in again" }
            let client = FirestoreClient(project: config.projectId, token: session.idToken)
            for report in file.reports {
                try await client.setDocument("devices/\(uid)/labs/\(report.date)",
                                             typed: report.typed(sex: file.sex, updatedAt: Self.isoFrac.string(from: Date())))
            }
            await loadLabs(client: client, uid: uid, full: true)
            return nil
        } catch FirestoreError.denied {
            return "Firestore refused this. Publish the updated firestore.rules, then try again."
        } catch {
            return "Not everything was saved. Try again. \(error.localizedDescription)"
        }
    }

    func removeLab(uid: String, date: String) async -> String? {
        guard let auth, let config else { return "Not configured" }
        do {
            guard let session = try await auth.currentSession() else { access = .needsSignIn; return "Please sign in again" }
            try await FirestoreClient(project: config.projectId, token: session.idToken).deleteDocument("devices/\(uid)/labs/\(date)")
            labs[uid]?.reports.removeAll { $0.date == date }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Mac notification when a medicine isn't ticked 2 h after its time (phone-local time), once per dose.
    private func notifyMissedMedicines(_ devices: [DeviceData]) {
        let key = "notifiedMissed"
        var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        var messages: [(String, String)] = []
        for d in devices {
            let zone = d.steps.last.flatMap { TimeZone(identifier: $0.zone) } ?? .current
            var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
            let fmt = DateFormatter(); fmt.calendar = cal; fmt.timeZone = zone; fmt.dateFormat = "yyyy-MM-dd"
            let today = fmt.string(from: Date())
            let done = checks[d.id]?[today] ?? [:]
            for slot in ChecklistSlot.slots(plans[d.id] ?? []) where slot.item.isMedicine {
                guard let t = slot.time, let due = slot.date(on: Date(), calendar: cal) else { continue }
                let id = "\(d.id)|\(today)|\(slot.key)"
                guard Date().timeIntervalSince(due) > 2 * 3600, done[slot.key] == nil, !seen.contains(id) else { continue }
                seen.insert(id)
                messages.append(("\(d.label): \(slot.item.name) not marked as taken", "Due at \(t) their time. It may also just not have synced yet."))
            }
        }
        UserDefaults.standard.set(Array(seen.suffix(500)), forKey: key)
        guard !messages.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            for (title, body) in messages {
                let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
                center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            }
        }
    }

    /// Local macOS notification for phones that started waiting since we last looked.
    private func notifyNewPending(_ ids: [String]) {
        let key = "notifiedPending"
        var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let fresh = ids.filter { !seen.contains($0) }
        seen.formUnion(ids)
        UserDefaults.standard.set(Array(seen), forKey: key)
        guard !fresh.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            for uid in fresh {
                let content = UNMutableNotificationContent()
                content.title = "New phone waiting for approval"
                content.body = "Phone ID …\(uid.suffix(8)). Open FitMesh to check it and approve."
                content.sound = .default
                center.add(UNNotificationRequest(identifier: "pending-\(uid)", content: content, trigger: nil))
            }
        }
    }

    /// macOS notification when a phone's health changes (e.g. "Mom: no sync for 6 h", then "syncing again").
    /// Needs the app running; stale alerts wait until a phone has been quiet for 6 h to avoid noise.
    private func notifyHealthChanges(_ devices: [DeviceData]) {
        let key = "lastHealth"
        var last = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        var messages: [(String, String)] = []
        for d in devices {
            var h = d.health
            if case .stale(let hb) = h, let hb, Date().timeIntervalSince(hb) < 6 * 3600 { h = .ok } // not yet worth an alert
            let prev = last[d.id]
            last[d.id] = h.key
            guard let prev, prev != h.key else { continue }
            if h.isAlert { messages.append(("\(d.label): \(h.title)", "Open FitMesh for details.")) }
            else if case .ok = h, prev.hasPrefix("problem") || prev == "stale" || prev == "watchStale" {
                messages.append(("\(d.label) is syncing again", "Back to normal."))
            }
        }
        UserDefaults.standard.set(last, forKey: key)
        guard !messages.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            for (title, body) in messages {
                let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
                center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            }
        }
    }

    /// Paging back: make sure records from `from` onwards are loaded (fetches a month at a time).
    func ensureHistory(uid: String, from: Date) async {
        guard let auth, let config, let have = loadedFrom[uid], from < have else { return }
        let start = Calendar.current.date(byAdding: .day, value: -30, to: from)!
        do {
            guard let session = try await auth.currentSession() else { return }
            let client = FirestoreClient(project: config.projectId, token: session.idToken)
            let parent = "devices/\(uid)"
            let iso = ISO8601DateFormatter()
            async let s = client.queryRange(parent: parent, collection: "steps", field: "date",
                                            lower: ["stringValue": ISO.day.string(from: start)], upper: ["stringValue": ISO.day.string(from: have)])
            async let n = client.queryRange(parent: parent, collection: "sleep", field: "end",
                                            lower: ["stringValue": iso.string(from: start)], upper: ["stringValue": iso.string(from: have)])
            let (steps, sleep) = try await (s, n)
            let keepCursor = cursor[uid]
            merge(uid: uid, steps: steps, sleep: sleep)
            cursor[uid] = keepCursor ?? cursor[uid] // older records must not move the "changed since" cursor
            loadedFrom[uid] = start
            devices = devices.map { d in
                guard d.id == uid else { return d }
                return DeviceData(id: d.id, label: d.label, enabled: d.enabled, metrics: d.metrics, status: d.status,
                                  steps: (stepCache[uid] ?? [:]).values.sorted { $0.date < $1.date },
                                  nights: (sleepCache[uid] ?? [:]).values.sorted { $0.end > $1.end })
            }
        } catch {
            // Older history is a nice-to-have: a page change cancels the load (retried when needed) and a
            // failure must not replace the whole dashboard with an error screen.
            if !Self.isCancellation(error) { print("history load failed: \(error.localizedDescription)") }
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    func signOut() async {
        await auth?.signOut()
        account = nil
        labs = [:]
        devices = []
        pending = []
        pulledAt = nil
        access = config == nil ? .unconfigured : .needsSignIn
    }

    // Incremental cache (reads cost quota): per device, records by id, the newest fetchedAt seen,
    // and the last upload time we already loaded data for.
    private var stepCache: [String: [String: StepDay]] = [:]
    private var sleepCache: [String: [String: Night]] = [:]
    private var cursor: [String: Date] = [:]
    private var loadedUpload: [String: Date] = [:]
    private var loadedFrom: [String: Date] = [:]   // oldest day fetched per device
    private static let initialDays = 60

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    private func merge(uid: String, steps: [FirestoreDoc], sleep: [FirestoreDoc]) {
        var sc = stepCache[uid] ?? [:], nc = sleepCache[uid] ?? [:]
        var newest = cursor[uid] ?? .distantPast
        for d in steps {
            guard let date = d.fields["date"] as? String, let day = ISO.day.date(from: date),
                  let count = d.fields["count"] as? Int else { continue }
            let fetched = ISO.date(d.fields["fetchedAt"])
            sc[date] = StepDay(date: date, day: day, count: count, zone: d.fields["zone"] as? String ?? "", fetchedAt: fetched)
            if let fetched, fetched > newest { newest = fetched }
        }
        for d in sleep {
            if let n = Night(id: d.id, d.fields) { nc[d.id] = n }
            if let fetched = ISO.date(d.fields["fetchedAt"]), fetched > newest { newest = fetched }
        }
        stepCache[uid] = sc; sleepCache[uid] = nc
        if newest > .distantPast { cursor[uid] = newest }
    }

    /// full: re-fetch the recent window for every device (manual ⌘R / Refresh button);
    /// otherwise incremental (records changed since the last look, only after a new upload).
    func refresh(full: Bool = false) async {
        if full { cursor.removeAll(); loadedUpload.removeAll(); loadedFrom.removeAll() }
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
                let parent = "devices/\(uid)"
                let status = DeviceStatus(try await client.document("\(parent)/status/current") ?? [:])
                if let since = cursor[uid] {
                    // Only after the phone reports a new upload, and only records written since.
                    if let up = status.lastSuccessfulUpload, up > (loadedUpload[uid] ?? .distantPast) {
                        let ts: Fields = ["timestampValue": Self.isoFrac.string(from: since)]
                        async let s = client.query(parent: parent, collection: "steps", field: "fetchedAt", op: "GREATER_THAN", value: ts)
                        async let n = client.query(parent: parent, collection: "sleep", field: "fetchedAt", op: "GREATER_THAN", value: ts)
                        merge(uid: uid, steps: try await s, sleep: try await n)
                        loadedUpload[uid] = up
                    }
                } else {
                    // First load for this device: recent window only.
                    let cutoff = Calendar.current.date(byAdding: .day, value: -Self.initialDays, to: Date())!
                    async let s = client.query(parent: parent, collection: "steps", field: "date", op: "GREATER_THAN_OR_EQUAL",
                                               value: ["stringValue": ISO.day.string(from: cutoff)])
                    async let n = client.query(parent: parent, collection: "sleep", field: "end", op: "GREATER_THAN_OR_EQUAL",
                                               value: ["stringValue": ISO8601DateFormatter().string(from: cutoff)])
                    merge(uid: uid, steps: try await s, sleep: try await n)
                    loadedUpload[uid] = status.lastSuccessfulUpload
                    loadedFrom[uid] = cutoff
                    if cursor[uid] == nil { cursor[uid] = Date() } // no data yet: later uploads arrive incrementally
                }
                loaded.append(DeviceData(
                    id: uid,
                    label: doc.fields["label"] as? String ?? "Unlabelled",
                    enabled: doc.fields["enabled"] as? Bool ?? false,
                    metrics: doc.fields["metrics"] as? [String] ?? [],
                    status: status,
                    steps: (stepCache[uid] ?? [:]).values.sorted { $0.date < $1.date },
                    nights: (sleepCache[uid] ?? [:]).values.sorted { $0.end > $1.end }))
            }
            for d in loaded {
                await loadChecklist(client: client, uid: d.id, full: full)
                await loadHeart(client: client, device: d, full: full)
                await loadLabs(client: client, uid: d.id, full: full)
            }
            notifyMissedMedicines(loaded.filter { !hidden.contains($0.id) })
            let approved = Set(loaded.map(\.id))
            pending = try await client.list("enrollments").map(\.id).filter { !approved.contains($0) }
            notifyNewPending(pending)
            notifyHealthChanges(loaded.filter { !hidden.contains($0.id) })
            devices = loaded.sorted { $0.label < $1.label }
            pulledAt = Date()
            access = .ready
            error = nil
        } catch FirestoreError.denied {
            access = .notAdmin
            devices = []
            pending = []
        } catch {
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
    }
}
