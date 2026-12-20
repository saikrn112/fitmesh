import Foundation
import SwiftUI

enum ISO {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain = ISO8601DateFormatter()
    static func date(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        return fractional.date(from: s) ?? plain.date(from: s)
    }
    /// Phone tick times look like 2026-12-10T08:05:12+05:30.
    static let offset: ISO8601DateFormatter = ISO8601DateFormatter()
    static let day: DateFormatter = {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
}

struct DeviceStatus {
    var heartbeat: Date?
    var lastSuccessfulUpload: Date?
    var lastError: String?
    var lastErrorAt: Date?
    /// Exception class behind READ_FAILED (phones ≥ 0.2.79), e.g. "RemoteException".
    var lastErrorDetail: String?
    var trigger: String?
    var version: String?
    var hcStatus: String?
    var steps = false, sleep = false, background = false, history = false
    var stepsNewestAt: Date?
    var sleepNewestAt: Date?
    var batteryUnrestricted: Bool?
    var hibernationExempt: Bool?
    var notificationsAllowed: Bool?
    var lastRunAt: Date?
    var lastRunResult: String?
    var interruptedCount: Int?
    var lastInterruptedAt: Date?
    var standbyBucket: String?
    /// Newest step written by the watch itself (phones ≥ 0.2.69); nil on older phones.
    var watchNewestAt: Date?
    var stepDevices: String?

    init(_ f: Fields) {
        heartbeat = ISO.date(f["heartbeat"])
        lastSuccessfulUpload = ISO.date(f["lastSuccessfulUpload"])
        lastError = f["lastError"] as? String
        lastErrorAt = ISO.date(f["lastErrorAt"])
        lastErrorDetail = f["lastErrorDetail"] as? String
        trigger = f["trigger"] as? String
        version = f["version"] as? String
        hcStatus = f["hcStatus"] as? String
        steps = f["stepsPermission"] as? Bool ?? false
        sleep = f["sleepPermission"] as? Bool ?? false
        background = f["backgroundPermission"] as? Bool ?? false
        history = f["historyPermission"] as? Bool ?? false
        stepsNewestAt = ISO.date(f["stepsNewestAt"])
        watchNewestAt = ISO.date(f["watchNewestAt"])
        stepDevices = f["stepDevices"] as? String
        sleepNewestAt = ISO.date(f["sleepNewestAt"])
        batteryUnrestricted = f["batteryUnrestricted"] as? Bool
        hibernationExempt = f["hibernationExempt"] as? Bool
        notificationsAllowed = f["notificationsAllowed"] as? Bool
        lastRunAt = ISO.date(f["lastRunAt"])
        lastRunResult = f["lastRunResult"] as? String
        interruptedCount = f["interruptedCount"] as? Int
        lastInterruptedAt = ISO.date(f["lastInterruptedAt"])
        standbyBucket = f["standbyBucket"] as? String
    }
}

struct StepDay: Identifiable {
    var id: String { date }
    let date: String
    let day: Date
    let count: Int
    let zone: String
    let fetchedAt: Date?
}

/// Stack order deep → light → REM → awake follows the validated categorical slot order.
enum Stage: String, CaseIterable, Identifiable {
    case deep, light, rem, awake, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .deep: "Deep"; case .light: "Light"; case .rem: "REM"; case .awake: "Awake"; case .other: "Unspecified"
        }
    }
    var color: Color {
        switch self {
        case .deep: Palette.sleepDeep; case .light: Palette.sleepLight; case .rem: Palette.sleepREM
        case .awake: Palette.sleepAwake; case .other: Palette.unspecified
        }
    }
    var isNonREM: Bool { self == .deep || self == .light }

    /// Health Connect stage name (as uploaded) or raw int → display group.
    static func from(name: String?, type: Int?) -> Stage {
        let n = name ?? [1: "awake", 2: "sleeping", 3: "out_of_bed", 4: "light", 5: "deep", 6: "rem", 7: "awake_in_bed"][type ?? 0] ?? "unknown"
        switch n {
        case "deep": return .deep
        case "light": return .light
        case "rem": return .rem
        case "awake", "awake_in_bed", "out_of_bed": return .awake
        default: return .other
        }
    }
}

struct Segment: Identifiable {
    let id = UUID()
    let stage: Stage
    let fromHours: Double
    let toHours: Double
}

/// One stage segment at its real clock time (for the timeline view).
struct TimedStage: Identifiable {
    /// Stable across recomputes, so SwiftUI keeps the same views (and hover state) between renders.
    var id: String { "\(stage.rawValue)-\(start.timeIntervalSince1970)-\(end.timeIntervalSince1970)" }
    let stage: Stage
    let start: Date
    let end: Date
    var minutes: Double { end.timeIntervalSince(start) / 60 }
}

struct Night: Identifiable {
    let id: String
    let start: Date
    let end: Date
    let source: String
    let modifiedAt: Date?
    let minutes: [Stage: Double]
    let segments: [Segment]
    let timeline: [TimedStage]

    /// 18:00 on the evening before the wake-up day; timeline x values are hours since this.
    var anchor: Date { Calendar.current.date(byAdding: .hour, value: -6, to: Calendar.current.startOfDay(for: end))! }
    func hours(_ d: Date) -> Double { d.timeIntervalSince(anchor) / 3600 }

    var asleepMinutes: Double { (minutes[.deep] ?? 0) + (minutes[.light] ?? 0) + (minutes[.rem] ?? 0) + (minutes[.other] ?? 0) }
    var inBedMinutes: Double { end.timeIntervalSince(start) / 60 }
    var label: String { end.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }

    init?(id: String, _ f: Fields) {
        guard let start = ISO.date(f["start"]), let end = ISO.date(f["end"]) else { return nil }
        self.id = id; self.start = start; self.end = end
        source = f["source"] as? String ?? "?"
        modifiedAt = ISO.date(f["modifiedAt"])
        var totals: [Stage: Double] = [:]
        var timed: [TimedStage] = []
        let stages = f["stages"] as? [Any] ?? []
        if stages.isEmpty {
            totals[.other] = end.timeIntervalSince(start) / 60
            timed = [TimedStage(stage: .other, start: start, end: end)]
        }
        for case let s as Fields in stages {
            guard let a = ISO.date(s["start"]), let b = ISO.date(s["end"]), b > a else { continue }
            let stage = Stage.from(name: s["stage"] as? String, type: s["type"] as? Int)
            totals[stage, default: 0] += b.timeIntervalSince(a) / 60
            timed.append(TimedStage(stage: stage, start: a, end: b))
        }
        minutes = totals
        timeline = timed.sorted { $0.start < $1.start }
        var acc = 0.0
        segments = Stage.allCases.compactMap { stage in
            guard let m = totals[stage], m > 0 else { return nil }
            defer { acc += m / 60 }
            return Segment(stage: stage, fromHours: acc, toHours: acc + m / 60)
        }
    }
}

/// One 5-minute average heart rate reading.
struct HeartPoint {
    let time: Date
    let bpm: Int
}

struct DeviceData: Identifiable, Hashable {
    let id: String
    let label: String
    let enabled: Bool
    let metrics: [String]
    let status: DeviceStatus
    let steps: [StepDay]
    let nights: [Night]

    var suffix: String { String(id.suffix(8)) }
    static func == (a: DeviceData, b: DeviceData) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

func formatHM(_ minutes: Double) -> String {
    let m = Int(minutes.rounded())
    return "\(m / 60)h \(String(format: "%02d", m % 60))m"
}

/// Operator-facing health of one device. Stale = no heartbeat for `staleAfter`; periodic sync is
/// every ~30 min but Android may defer it, so the threshold is deliberately loose.
enum DeviceHealth {
    static let staleAfter: TimeInterval = 3 * 3600
    case ok, stale(Date?), problem(String), paused, awaitingFirstSync, watchStale(Date?)
    /// Phone checks in but its newest steps are this old: the watch/source app likely stopped syncing.
    static let watchStaleAfter: TimeInterval = 12 * 3600

    /// Plain-language names for the phone's error codes.
    static func describe(_ code: String) -> String {
        [
            "STOPPED_BY_PARTICIPANT": "Stopped on the phone",
            "PERMISSION_MISSING": "Health access turned off",
            "BG_PERMISSION_MISSING": "Background access turned off",
            "HC_UNAVAILABLE": "Health Connect unavailable",
            "FIRESTORE_DENIED": "Upload refused (rules)",
            "READ_FAILED": "Couldn't read Health Connect",
            "HC_RATE_LIMITED": "Health Connect rate-limited reads",
            "QUOTA_EXCEEDED": "Firebase daily limit reached",
            "NETWORK_TIMEOUT": "No internet", "NETWORK_UNAVAILABLE": "No internet",
            "UPLOAD_FAILED": "Upload didn't finish",
            "OK": "ok", "NOT_APPROVED": "Waiting for approval", "UNEXPECTED": "Unexpected error",
        ][code] ?? code
    }

    var symbol: String {
        switch self {
        case .ok: "checkmark.circle.fill"; case .stale: "clock.badge.exclamationmark.fill"
        case .problem: "exclamationmark.triangle.fill"; case .paused: "pause.circle.fill"
        case .awaitingFirstSync: "hourglass.circle.fill"
        case .watchStale: "applewatch.slash"
        }
    }
    var color: Color {
        switch self {
        case .ok: Palette.good; case .stale, .paused: Palette.warning; case .problem: Palette.critical
        case .awaitingFirstSync: Palette.sleepLight
        case .watchStale: Palette.warning
        }
    }
    var title: String {
        switch self {
        case .ok: "Healthy"
        case .stale(let d): d.map { "Stale · last heard \($0.formatted(.relative(presentation: .named)))" } ?? "Never synced"
        case .problem(let code): DeviceHealth.describe(code)
        case .watchStale(let d): d.map { "Watch data stale · newest steps \($0.formatted(.relative(presentation: .named)))" } ?? "No recent watch data"
        case .paused: "Paused by you"
        case .awaitingFirstSync: "Approved · waiting for first sync"
        }
    }
}

extension DeviceHealth {
    /// Stable key for change detection (notifications fire when this changes).
    var key: String {
        switch self {
        case .ok: "ok"; case .stale: "stale"; case .problem(let c): "problem:\(c)"; case .paused: "paused"
        case .awaitingFirstSync: "awaiting"; case .watchStale: "watchStale"
        }
    }
    var isAlert: Bool { switch self { case .stale, .problem, .watchStale: true; default: false } }
}

extension DeviceData {
    var health: DeviceHealth {
        if !enabled { return .paused }
        // The phone's last report predates approval: not an error, just no sync since.
        if status.lastError == "NOT_APPROVED" { return status.lastSuccessfulUpload == nil ? .awaitingFirstSync : .stale(status.heartbeat) }
        if let e = status.lastError { return .problem(e) }
        guard let hb = status.heartbeat, Date().timeIntervalSince(hb) < DeviceHealth.staleAfter else { return .stale(status.heartbeat) }
        if let w = status.watchNewestAt {
            // Watch-specific: quiet for 5 h in their daytime (10–21 h), or 14 h at any time.
            let age = Date().timeIntervalSince(w)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = steps.last.flatMap { TimeZone(identifier: $0.zone) } ?? .current
            let hour = cal.component(.hour, from: Date())
            if age > 14 * 3600 || ((10..<21).contains(hour) && age > 5 * 3600) { return .watchStale(w) }
        } else if let newest = status.stepsNewestAt, Date().timeIntervalSince(newest) > DeviceHealth.watchStaleAfter {
            return .watchStale(newest)
        }
        return .ok
    }
}
