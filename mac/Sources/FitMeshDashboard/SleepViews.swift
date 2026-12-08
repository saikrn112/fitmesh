import SwiftUI

/// One sleep day: every session whose end falls in [18:00 the evening before, 18:00 on that day).
/// Evening sleep, overnight sleep and daytime naps share one continuous 24 h row; no night/nap split.
struct SleepDay: Identifiable {
    let id: Date                 // window start (18:00 the evening before)
    let windowStart: Date
    let sessions: [Night]        // chronological
    /// Computed once here: views read these many times per render.
    let timeline: [TimedStage]
    let minutes: [Stage: Double]
    let asleepMinutes: Double
    /// Minutes that overlapping sessions would have double-counted (shown as a hint).
    let overlapMinutes: Double

    init(id: Date, windowStart: Date, sessions: [Night]) {
        self.id = id; self.windowStart = windowStart; self.sessions = sessions
        let t = Self.merge(sessions)
        timeline = t
        let m = t.reduce(into: [Stage: Double]()) { acc, seg in acc[seg.stage, default: 0] += seg.minutes }
        minutes = m
        asleepMinutes = m.filter { $0.key != .awake }.values.reduce(0, +)
        overlapMinutes = sessions.flatMap(\.timeline).reduce(0) { $0 + $1.minutes } - t.reduce(0) { $0 + $1.minutes }
    }
    var label: String { windowStart.addingTimeInterval(24 * 3600 - 1).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
    /// One non-overlapping timeline. Sources (e.g. Samsung Health) can keep several overlapping
    /// versions of the same night with different stage scoring, so we never mix them: sessions are
    /// taken in priority order (most recently modified, then longest) and each later session only
    /// fills time the earlier ones don't cover. Stages for any stretch come from a single recording.
    private static func merge(_ sessions: [Night]) -> [TimedStage] {
        let ordered = sessions.sorted {
            switch ($0.modifiedAt, $1.modifiedAt) {
            case let (a?, b?) where a != b: return a > b
            default: return $0.inBedMinutes > $1.inBedMinutes
            }
        }
        var covered: [(Date, Date)] = []
        var out: [TimedStage] = []
        for session in ordered {
            for seg in session.timeline {
                // Subtract already-covered spans from this segment.
                var pieces = [(seg.start, seg.end)]
                for (cs, ce) in covered {
                    pieces = pieces.flatMap { (a, b) -> [(Date, Date)] in
                        if ce <= a || cs >= b { return [(a, b)] }
                        var r: [(Date, Date)] = []
                        if cs > a { r.append((a, cs)) }
                        if ce < b { r.append((ce, b)) }
                        return r
                    }
                }
                out += pieces.filter { $0.1 > $0.0 }.map { TimedStage(stage: seg.stage, start: $0.0, end: $0.1) }
            }
            covered.append((session.start, session.end))
        }
        return out.sorted { $0.start < $1.start }
    }
    var sources: String { Set(sessions.map(\.source)).sorted().joined(separator: ", ") }
    func hours(_ d: Date) -> Double { d.timeIntervalSince(windowStart) / 3600 }

    static func group(_ nights: [Night]) -> [SleepDay] {
        let cal = Calendar.current
        func windowStart(for end: Date) -> Date {
            // The 24 h window that ends at the first 18:00 after `end`.
            var d = cal.date(bySettingHour: 18, minute: 0, second: 0, of: end)!
            if d <= end { d = cal.date(byAdding: .day, value: 1, to: d)! }
            return cal.date(byAdding: .day, value: -1, to: d)!
        }
        let byWindow = Dictionary(grouping: nights) { windowStart(for: $0.end) }
        return byWindow.keys.sorted(by: >).map { w in
            SleepDay(id: w, windowStart: w, sessions: byWindow[w]!.sorted { $0.start < $1.start })
        }
    }
}

struct SleepCard: View {
    let nights: [Night]
    let windowEnd: Date
    @State private var showTable = false
    @AppStorage("sleepTimeline") private var timeline = true

    /// The 14 sleep days ending at `windowEnd` (only nearby sessions are grouped; history can be years).
    private var days: [SleepDay] {
        let cal = Calendar.current
        let upper = cal.date(bySettingHour: 18, minute: 0, second: 0, of: windowEnd)!
        let lower = cal.date(byAdding: .day, value: -14, to: upper)!
        return Array(SleepDay.group(nights.filter { $0.end > lower && $0.end <= upper }).prefix(14))
    }
    var body: some View {
        let days = days
        let stagesPresent = Stage.allCases.filter { s in days.contains { ($0.minutes[s] ?? 0) > 0 } }
        Card(title: "Sleep",
             hero: days.first.map { formatHM($0.asleepMinutes) },
             subtitle: days.first.map { "asleep · \($0.label)" + ($0.sessions.count > 1 ? " · \($0.sessions.count) sessions" : "") },
             showTable: $showTable) {
            if days.isEmpty {
                Text("No sleep sessions uploaded yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else if showTable {
                SleepTable(days: days)
            } else {
                HStack(spacing: 16) {
                    Picker("View", selection: $timeline) {
                        Text("Timeline").tag(true); Text("Totals").tag(false)
                    }
                    .pickerStyle(.segmented).fixedSize().labelsHidden()
                    Spacer()
                    StageLegend(stages: stagesPresent)
                }
                if timeline { SleepTimelineRows(days: days) } else { SleepTotalsRows(days: days) }
            }
        }
    }
}

struct StageLegend: View {
    let stages: [Stage]
    var body: some View {
        HStack(spacing: 14) {
            ForEach(stages) { s in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 10, height: 10)
                    Text(s.label + (s.isNonREM ? " (non-REM)" : ""))
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

/// Shared row layout: label | plot | total.
private enum RowLayout {
    static let labelWidth: CGFloat = 92
    static let totalWidth: CGFloat = 120
    static let rowHeight: CGFloat = 22
    static let rowSpacing: CGFloat = 10
}

private struct HourAxis: View {
    let ticks: [(x: Double, label: String)]
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, t in
                    Text(t.label).font(.caption).foregroundStyle(.secondary).fixedSize()
                        .position(x: t.x * g.size.width, y: 8)
                }
            }
        }
        .frame(height: 16)
    }
}

private struct GridLines: View {
    let xs: [Double]
    var body: some View {
        GeometryReader { g in
            Path { p in
                for x in xs {
                    p.move(to: CGPoint(x: x * g.size.width, y: 0))
                    p.addLine(to: CGPoint(x: x * g.size.width, y: g.size.height))
                }
            }
            .stroke(Color.secondary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
    }
}

private struct DayTotal: View {
    let day: SleepDay
    var body: some View {
        HStack(spacing: 6) {
            Text(formatHM(day.asleepMinutes)).font(.callout.weight(.semibold)).monospacedDigit()
            if day.sessions.count > 1 {
                Text("· \(day.sessions.count) sessions").font(.caption).foregroundStyle(.secondary)
                    .help(day.overlapMinutes > 1
                          ? "Sessions overlapped by \(formatHM(day.overlapMinutes)); counted once."
                          : "\(day.sessions.count) separate sleep sessions")
            }
        }
        .frame(width: RowLayout.totalWidth, alignment: .leading)
    }
}

private struct HoverDetail: View {
    let stage: Stage?
    let text: String?
    let hint: String
    var body: some View {
        Group {
            if let text {
                HStack(spacing: 8) {
                    if let stage { RoundedRectangle(cornerRadius: 2).fill(stage.color).frame(width: 10, height: 10) }
                    Text(text)
                }
            } else {
                Text(hint).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(minHeight: 20, alignment: .leading)
        .padding(.top, 4)
    }
}

/// Timeline: each day's sleep (all sessions) at real clock time on a fixed 18:00 → 18:00 axis.
struct SleepTimelineRows: View {
    let days: [SleepDay]
    @State private var hovered: (day: SleepDay, seg: TimedStage)?
    private static let ticks: [(x: Double, label: String)] = stride(from: 0.0, through: 24, by: 3)
        .map { (x: $0 / 24, label: String(format: "%02d:00", (18 + Int($0)) % 24)) }

    var body: some View {
        VStack(alignment: .leading, spacing: RowLayout.rowSpacing) {
            ForEach(days) { day in
                HStack(spacing: 10) {
                    Text(day.label).font(.callout).frame(width: RowLayout.labelWidth, alignment: .trailing)
                    GeometryReader { g in
                        let k = g.size.width / 24
                        ZStack(alignment: .topLeading) {
                            Rectangle().fill(Color.secondary.opacity(0.05))
                            GridLines(xs: Self.ticks.map(\.x))
                            ForEach(day.timeline) { seg in
                                let a = max(0, day.hours(seg.start)), b = min(24, day.hours(seg.end))
                                Rectangle()
                                    .fill(seg.stage.color)
                                    .opacity(hovered == nil || hovered?.seg.id == seg.id ? 1 : 0.45)
                                    .frame(width: max(1.5, (b - a) * k), height: RowLayout.rowHeight)
                                    .offset(x: a * k)
                                    .onHover { inside in
                                        if inside { hovered = (day, seg) } else if hovered?.seg.id == seg.id { hovered = nil }
                                    }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .frame(height: RowLayout.rowHeight)
                    DayTotal(day: day)
                }
            }
            HStack(spacing: 10) {
                Color.clear.frame(width: RowLayout.labelWidth, height: 1)
                HourAxis(ticks: Self.ticks)
                Color.clear.frame(width: RowLayout.totalWidth, height: 1)
            }
            if let h = hovered {
                HoverDetail(stage: h.seg.stage,
                            text: "\(h.seg.stage.label)\(h.seg.stage.isNonREM ? " (non-REM)" : "") · \(h.seg.start.formatted(date: .omitted, time: .shortened)) → \(h.seg.end.formatted(date: .omitted, time: .shortened)) · \(formatHM(h.seg.minutes)) · \(h.day.label)",
                            hint: "")
            } else {
                HoverDetail(stage: nil, text: nil,
                            hint: "Each row runs 18:00 → 18:00, so overnight sleep and naps sit on one line. Hover for details.")
            }
        }
    }
}

/// Totals: per day, all stage minutes stacked, with the asleep total.
struct SleepTotalsRows: View {
    let days: [SleepDay]
    @State private var info: (stage: Stage?, text: String)?

    private var maxHours: Double {
        let m = days.map { $0.minutes.values.reduce(0, +) / 60 }.max() ?? 8
        return max(4, (m / 2).rounded(.up) * 2)
    }

    var body: some View {
        let ticks = stride(from: 0.0, through: maxHours, by: 2).map { (x: $0 / maxHours, label: "\(Int($0))h") }
        VStack(alignment: .leading, spacing: RowLayout.rowSpacing) {
            ForEach(days) { day in
                let mins = day.minutes
                HStack(spacing: 10) {
                    Text(day.label).font(.callout).frame(width: RowLayout.labelWidth, alignment: .trailing)
                    GeometryReader { g in
                        let k = g.size.width / maxHours
                        ZStack(alignment: .leading) {
                            GridLines(xs: ticks.map(\.x))
                            HStack(spacing: 2) {
                                ForEach(Stage.allCases.filter { (mins[$0] ?? 0) > 0 }) { s in
                                    RoundedRectangle(cornerRadius: 3).fill(s.color)
                                        .frame(width: max(1, (mins[s] ?? 0) / 60 * k - 2))
                                        .onHover { inside in
                                            let total = mins.values.reduce(0, +)
                                            info = inside ? (s, "\(s.label)\(s.isNonREM ? " (non-REM)" : "") · \(formatHM(mins[s] ?? 0)) (\(Int(((mins[s] ?? 0) / max(total, 1) * 100).rounded()))%) · \(day.label)") : nil
                                        }
                                }
                            }
                        }
                    }
                    .frame(height: RowLayout.rowHeight)
                    DayTotal(day: day)
                }
            }
            HStack(spacing: 10) {
                Color.clear.frame(width: RowLayout.labelWidth, height: 1)
                HourAxis(ticks: ticks)
                Color.clear.frame(width: RowLayout.totalWidth, height: 1)
            }
            HoverDetail(stage: info?.stage, text: info?.text, hint: "Hover a bar for stage details. All of the day's sessions are combined.")
        }
    }
}

struct SleepTable: View {
    let days: [SleepDay]
    private func cell(_ d: SleepDay, _ s: Stage) -> String { (d.minutes[s] ?? 0) > 0 ? formatHM(d.minutes[s]!) : "–" }
    var body: some View {
        Table(days) {
            TableColumn("Day") { Text($0.label) }
            TableColumn("Sessions") { d in
                Text(d.sessions.map { "\($0.start.formatted(date: .omitted, time: .shortened))–\($0.end.formatted(date: .omitted, time: .shortened))" }.joined(separator: ", "))
            }
            TableColumn("Asleep") { Text(formatHM($0.asleepMinutes)).monospacedDigit() }
            TableColumn("Deep") { Text(cell($0, .deep)).monospacedDigit() }
            TableColumn("Light") { Text(cell($0, .light)).monospacedDigit() }
            TableColumn("REM") { Text(cell($0, .rem)).monospacedDigit() }
            TableColumn("Awake") { Text(cell($0, .awake)).monospacedDigit() }
            TableColumn("Source") { Text($0.sources) }
        }
        .frame(minHeight: 280)
    }
}
