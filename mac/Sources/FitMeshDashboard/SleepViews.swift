import SwiftUI

/// One wake-up day: its main sleep (longest session) plus any naps that end the same day.
struct SleepDay: Identifiable {
    let id: String
    let main: Night
    let naps: [Night]
    var label: String { main.end.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
    var napMinutes: Double { naps.reduce(0) { $0 + $1.asleepMinutes } }
    var dayMinutes: Double { main.asleepMinutes + napMinutes }
    /// Naps' stage minutes combined (for the naps mini bar).
    var napStageMinutes: [Stage: Double] {
        naps.reduce(into: [:]) { acc, n in for (k, v) in n.minutes { acc[k, default: 0] += v } }
    }

    static func group(_ nights: [Night]) -> [SleepDay] {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: nights) { cal.startOfDay(for: $0.end) }
        return byDay.keys.sorted(by: >).compactMap { day in
            let sessions = byDay[day]!.sorted { $0.inBedMinutes > $1.inBedMinutes }
            guard let main = sessions.first else { return nil }
            return SleepDay(id: main.id, main: main, naps: Array(sessions.dropFirst()))
        }
    }
}

struct SleepCard: View {
    let nights: [Night]
    @State private var showTable = false
    @State private var selectedID: String?
    @AppStorage("sleepTimeline") private var timeline = false

    private var days: [SleepDay] { Array(SleepDay.group(nights).prefix(14)) }
    private var stagesPresent: [Stage] { Stage.allCases.filter { s in days.contains { ($0.main.minutes[s] ?? 0) > 0 } } }
    private var focus: SleepDay? { days.first { $0.id == selectedID } ?? days.first }

    var body: some View {
        Card(title: "Sleep",
             hero: days.first.map { formatHM($0.main.asleepMinutes) },
             subtitle: days.first.map { "asleep, night ending \($0.main.end.formatted(.dateTime.weekday(.wide).day()))" },
             showTable: $showTable) {
            if days.isEmpty {
                Text("No sleep sessions uploaded yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else if showTable {
                SleepTable(days: days)
            } else {
                HStack(spacing: 16) {
                    Picker("View", selection: $timeline) {
                        Text("Totals").tag(false); Text("Timeline").tag(true)
                    }
                    .pickerStyle(.segmented).fixedSize().labelsHidden()
                    Spacer()
                    StageLegend(stages: stagesPresent)
                }
                if timeline {
                    SleepTimelineRows(days: days)
                } else {
                    SleepTotalsRows(days: days, selectedID: $selectedID)
                    if let d = focus { NightBreakdown(night: d.main) }
                }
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

/// Shared row layout: label | night plot | night total | naps (mini bar + total) | day total.
private enum RowLayout {
    static let labelWidth: CGFloat = 92
    static let nightTotalWidth: CGFloat = 64
    static let napBarWidth: CGFloat = 110
    static let napTextWidth: CGFloat = 76
    static let dayTotalWidth: CGFloat = 70
    static var trailingWidth: CGFloat { nightTotalWidth + napBarWidth + napTextWidth + dayTotalWidth + 3 * 10 }
    static let rowHeight: CGFloat = 22
    static let rowSpacing: CGFloat = 10
}

/// Column headers aligned with the trailing columns.
private struct TrailingHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            Text("Night").frame(width: RowLayout.nightTotalWidth, alignment: .leading)
            Text("Naps").frame(width: RowLayout.napBarWidth + 10 + RowLayout.napTextWidth, alignment: .leading)
            Text("Day total").frame(width: RowLayout.dayTotalWidth, alignment: .leading)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// Night total, naps mini bar + total/count, and day total for one row.
private struct TrailingColumns: View {
    let day: SleepDay
    let maxNapMinutes: Double
    var body: some View {
        HStack(spacing: 10) {
            Text(formatHM(day.main.asleepMinutes)).font(.callout.weight(.semibold)).monospacedDigit()
                .frame(width: RowLayout.nightTotalWidth, alignment: .leading)
            GeometryReader { g in
                let k = g.size.width / max(maxNapMinutes, 30)
                HStack(spacing: 1) {
                    ForEach(Stage.allCases.filter { (day.napStageMinutes[$0] ?? 0) > 0 }) { s in
                        RoundedRectangle(cornerRadius: 2).fill(s.color)
                            .frame(width: max(1, (day.napStageMinutes[s] ?? 0) * k - 1))
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(width: RowLayout.napBarWidth, height: RowLayout.rowHeight - 6)
            .background(Color.secondary.opacity(day.naps.isEmpty ? 0 : 0.06), in: RoundedRectangle(cornerRadius: 3))
            .help(day.naps.map { "\($0.start.formatted(date: .omitted, time: .shortened))–\($0.end.formatted(date: .omitted, time: .shortened)) · \(formatHM($0.asleepMinutes))" }.joined(separator: "\n"))
            Group {
                if day.naps.isEmpty { Text("–").foregroundStyle(.tertiary) }
                else { Text("\(formatHM(day.napMinutes)) · \(day.naps.count)").monospacedDigit() }
            }
            .font(.callout).frame(width: RowLayout.napTextWidth, alignment: .leading)
            Text(formatHM(day.dayMinutes)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: RowLayout.dayTotalWidth, alignment: .leading)
        }
    }
}

/// Faint vertical grid + tick labels under the plot column.
private struct HourAxis: View {
    let ticks: [(x: Double, label: String)] // x in 0...1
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

/// Totals: per day, stage durations stacked from 0h, with the asleep total at the end of the bar.
struct SleepTotalsRows: View {
    let days: [SleepDay]
    @Binding var selectedID: String?
    @State private var hover: String?
    private var maxNapMinutes: Double { days.map(\.napMinutes).max() ?? 0 }

    private var maxHours: Double {
        let m = days.map { $0.main.segments.last?.toHours ?? 0 }.max() ?? 8
        return max(4, (m / 2).rounded(.up) * 2)
    }

    var body: some View {
        let ticks = stride(from: 0.0, through: maxHours, by: 2).map { (x: $0 / maxHours, label: "\(Int($0))h") }
        VStack(alignment: .leading, spacing: RowLayout.rowSpacing) {
            HStack { Spacer(); TrailingHeader() }
            ForEach(days) { day in
                let selected = (selectedID ?? days.first?.id) == day.id
                HStack(spacing: 10) {
                    Text(day.label).font(.callout.weight(selected ? .semibold : .regular))
                        .frame(width: RowLayout.labelWidth, alignment: .trailing)
                    GeometryReader { g in
                        let k = g.size.width / maxHours
                        ZStack(alignment: .leading) {
                            GridLines(xs: ticks.map(\.x))
                            HStack(spacing: 2) {
                                ForEach(day.main.segments) { seg in
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(seg.stage.color)
                                        .frame(width: max(1, (seg.toHours - seg.fromHours) * k - 2))
                                        .help("\(seg.stage.label): \(formatHM((seg.toHours - seg.fromHours) * 60))")
                                }
                            }
                        }
                    }
                    .frame(height: RowLayout.rowHeight)
                    TrailingColumns(day: day, maxNapMinutes: maxNapMinutes)
                }
                .padding(.vertical, 2)
                .background(selected ? Color.accentColor.opacity(0.08) : (hover == day.id ? Color.secondary.opacity(0.06) : .clear),
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onTapGesture { selectedID = day.id }
                .onHover { hover = $0 ? day.id : (hover == day.id ? nil : hover) }
            }
            HStack(spacing: 10) {
                Color.clear.frame(width: RowLayout.labelWidth, height: 1)
                HourAxis(ticks: ticks)
                Color.clear.frame(width: RowLayout.trailingWidth, height: 1)
            }
        }
    }
}

/// Timeline: each day's main sleep at real clock time on a shared evening→morning axis.
struct SleepTimelineRows: View {
    let days: [SleepDay]
    @State private var hovered: (day: SleepDay, seg: TimedStage)?
    private var maxNapMinutes: Double { days.map(\.napMinutes).max() ?? 0 }

    /// Axis in hours since 18:00 the evening before waking, fitted to the main sessions only.
    private var domain: ClosedRange<Double> {
        let lo = days.map { $0.main.hours($0.main.start) }.min() ?? 4
        let hi = days.map { $0.main.hours($0.main.end) }.max() ?? 14
        return max(0, lo.rounded(.down))...min(24, max(lo + 4, hi.rounded(.up)))
    }
    private func clock(_ h: Double) -> String { String(format: "%02d:00", (18 + Int(h)) % 24) }

    var body: some View {
        let d = domain, span = d.upperBound - d.lowerBound
        let step: Double = span > 12 ? 3 : 2
        let ticks = stride(from: (d.lowerBound / step).rounded(.up) * step, through: d.upperBound, by: step)
            .map { (x: ($0 - d.lowerBound) / span, label: clock($0)) }
        VStack(alignment: .leading, spacing: RowLayout.rowSpacing) {
            HStack { Spacer(); TrailingHeader() }
            ForEach(days) { day in
                HStack(spacing: 10) {
                    Text(day.label).font(.callout).frame(width: RowLayout.labelWidth, alignment: .trailing)
                    GeometryReader { g in
                        let k = g.size.width / span
                        ZStack(alignment: .topLeading) {
                            GridLines(xs: ticks.map(\.x))
                            ForEach(day.main.timeline) { seg in
                                let x0 = (day.main.hours(seg.start) - d.lowerBound) * k
                                let w = max(1.5, seg.minutes / 60 * k)
                                Rectangle()
                                    .fill(seg.stage.color)
                                    .opacity(hovered == nil || hovered?.seg.id == seg.id ? 1 : 0.45)
                                    .frame(width: w, height: RowLayout.rowHeight)
                                    .offset(x: x0)
                                    .onHover { inside in
                                        if inside { hovered = (day, seg) } else if hovered?.seg.id == seg.id { hovered = nil }
                                    }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .frame(height: RowLayout.rowHeight)
                    TrailingColumns(day: day, maxNapMinutes: maxNapMinutes)
                }
            }
            HStack(spacing: 10) {
                Color.clear.frame(width: RowLayout.labelWidth, height: 1)
                HourAxis(ticks: ticks)
                Color.clear.frame(width: RowLayout.trailingWidth, height: 1)
            }
            Group {
                if let h = hovered {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(h.seg.stage.color).frame(width: 10, height: 10)
                        Text("\(h.seg.stage.label)\(h.seg.stage.isNonREM ? " (non-REM)" : "")").bold()
                        Text("\(h.seg.start.formatted(date: .omitted, time: .shortened)) → \(h.seg.end.formatted(date: .omitted, time: .shortened)) · \(formatHM(h.seg.minutes))")
                        Text("· \(h.day.label)").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Hover a segment for its stage and time; hover a naps bar for each nap's time.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.top, 4)
        }
    }
}

struct SleepTable: View {
    let days: [SleepDay]
    private func cell(_ n: Night, _ s: Stage) -> String { (n.minutes[s] ?? 0) > 0 ? formatHM(n.minutes[s]!) : "–" }
    var body: some View {
        Table(days) {
            TableColumn("Night ending") { Text($0.main.end.formatted(date: .abbreviated, time: .omitted)) }
            TableColumn("In bed") { Text("\($0.main.start.formatted(date: .omitted, time: .shortened)) → \($0.main.end.formatted(date: .omitted, time: .shortened))") }
            TableColumn("Asleep") { Text(formatHM($0.main.asleepMinutes)).monospacedDigit() }
            TableColumn("Deep") { Text(cell($0.main, .deep)).monospacedDigit() }
            TableColumn("Light") { Text(cell($0.main, .light)).monospacedDigit() }
            TableColumn("REM") { Text(cell($0.main, .rem)).monospacedDigit() }
            TableColumn("Awake") { Text(cell($0.main, .awake)).monospacedDigit() }
            TableColumn("Naps") { Text($0.naps.isEmpty ? "–" : formatHM($0.napMinutes)).monospacedDigit() }
            TableColumn("Source") { Text($0.main.source) }
        }
        .frame(minHeight: 280)
    }
}
