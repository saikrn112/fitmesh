import Charts
import SwiftUI

/// Summary periods, Health-style: D (the day pages) and W / M / 6M / Y trends.
enum TrendPeriod: String, CaseIterable, Identifiable {
    case day = "D", week = "W", month = "M", halfYear = "6M", year = "Y"
    var id: String { rawValue }

    /// Days covered by one page.
    var days: Int { switch self { case .day: 1; case .week: 7; case .month: 30; case .halfYear: 182; case .year: 365 } }
    /// Bars are days (W, M), weeks (6M) or months (Y); a bar is the daily average over its days.
    var bucket: Calendar.Component { switch self { case .halfYear: .weekOfYear; case .year: .month; default: .day } }
    var bucketLabel: String { switch self { case .halfYear: "weekly average"; case .year: "monthly average"; default: "per day" } }
}

/// One bucket's daily average for one person (nil = no data at all in the bucket; never zero).
private struct Bucket: Identifiable {
    let start: Date
    let steps: Double?
    let sleep: [Stage: Double]?   // asleep stage minutes, daily average
    var id: Date { start }
    var asleep: Double? { sleep.map { $0.values.reduce(0, +) } }
}

private struct PersonTrend: Identifiable {
    let device: DeviceData
    let buckets: [Bucket]
    var id: String { device.id }
    var stepsAvg: Double? { avg(buckets.compactMap(\.steps)) }
    var sleepAvg: Double? { avg(buckets.compactMap(\.asleep)) }
    private func avg(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
}

struct TrendsView: View {
    @Environment(Store.self) private var store
    let period: TrendPeriod
    /// 0 = the page ending today; 1 = the one before, …
    @State private var pagesBack = 0

    private var range: (start: Date, end: Date) {   // [start, end) in whole days
        let cal = Calendar.current
        let end = cal.date(byAdding: .day, value: 1 - pagesBack * period.days, to: cal.startOfDay(for: Date()))!
        let start = cal.date(byAdding: .day, value: -period.days, to: end)!
        return (start, end)
    }

    var body: some View {
        let devices = store.visibleDevices
        let r = range
        let trends = devices.map { PersonTrend(device: $0, buckets: Self.buckets(for: $0, period: period, start: r.start, end: r.end)) }
        // Shared y-scales so people compare at a glance.
        let stepsMax = max(1000, trends.flatMap { $0.buckets.compactMap(\.steps) }.max() ?? 0)
        let sleepMax = max(8 * 60, trends.flatMap { $0.buckets.compactMap(\.asleep) }.max() ?? 0)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(r)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: max(1, min(2, trends.count))),
                          spacing: 14) {
                    ForEach(trends) { t in
                        VStack(alignment: .leading, spacing: 18) {
                            HStack {
                                Text(t.device.label).font(.title2.bold())
                                Spacer()
                                Label(t.device.health.title, systemImage: t.device.health.symbol)
                                    .font(.caption.weight(.medium)).foregroundStyle(t.device.health.color)
                            }
                            StepsTrend(buckets: t.buckets, period: period, average: t.stepsAvg, yMax: stepsMax, domain: r)
                            Divider()
                            SleepTrend(buckets: t.buckets, period: period, average: t.sleepAvg, yMax: sleepMax, domain: r)
                        }
                        .padding(18)
                        .background(.background, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
                    }
                }
                Text("Bars are \(period.bucketLabel); averages count only days with data (missing days are gaps, never zero). Sleep is time asleep, by stage, for the night ending that morning.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 36).padding(.vertical, 20)
        }
        .onChange(of: period) { pagesBack = 0 }
        .task(id: "\(period.rawValue)-\(pagesBack)") {
            for d in devices { await store.ensureHistory(uid: d.id, from: r.start) }
        }
    }

    private func header(_ r: (start: Date, end: Date)) -> some View {
        let last = Calendar.current.date(byAdding: .day, value: -1, to: r.end)!
        let sameYear = Calendar.current.isDate(r.start, equalTo: last, toGranularity: .year)
        let from = r.start.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        return HStack(spacing: 10) {
            Text("\(from) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))").font(.largeTitle.bold())
            Spacer()
            if pagesBack > 0 { Button("Latest") { pagesBack = 0 } }
            ControlGroup {
                Button { pagesBack += 1 } label: { Label("Earlier", systemImage: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                    // Phones upload up to 2 years of history; nothing exists before that.
                    .disabled(r.start <= Calendar.current.date(byAdding: .day, value: -730, to: Date())!)
                Button { pagesBack -= 1 } label: { Label("Later", systemImage: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                    .disabled(pagesBack == 0)
            }
            .fixedSize()
        }
    }

    /// Daily values in [start, end), averaged into the period's buckets.
    private static func buckets(for d: DeviceData, period: TrendPeriod, start: Date, end: Date) -> [Bucket] {
        let cal = Calendar.current
        let steps = Dictionary(d.steps.filter { $0.day >= start && $0.day < end }.map { (cal.startOfDay(for: $0.day), Double($0.count)) },
                               uniquingKeysWith: { a, _ in a })
        // Sleep days whose 18:00 → 18:00 window ends on a day in range (window start = 18:00 the day before).
        let lower = cal.date(byAdding: .hour, value: -6, to: start)!, upper = cal.date(byAdding: .hour, value: -6, to: end)!
        var sleep: [Date: [Stage: Double]] = [:]
        for day in SleepDay.group(d.nights.filter { $0.end >= lower && $0.end < upper.addingTimeInterval(24 * 3600) }) {
            let wake = cal.startOfDay(for: day.windowStart.addingTimeInterval(24 * 3600 - 1))
            guard wake >= start, wake < end else { continue }
            let asleep = day.minutes.filter { $0.key != .awake }
            if !asleep.isEmpty { sleep[wake] = asleep }
        }
        // Bucket starts.
        var starts: [Date] = []
        var b = cal.dateInterval(of: period.bucket, for: start)!.start
        while b < end { starts.append(b); b = cal.date(byAdding: period.bucket, value: 1, to: b)! }
        return starts.map { s in
            let e = cal.date(byAdding: period.bucket, value: 1, to: s)!
            let st = steps.filter { $0.key >= s && $0.key < e && $0.key >= start }.map(\.value)
            let sl = sleep.filter { $0.key >= s && $0.key < e && $0.key >= start }.map(\.value)
            var stages: [Stage: Double] = [:]
            for n in sl { for (k, v) in n { stages[k, default: 0] += v / Double(sl.count) } }
            return Bucket(start: s, steps: st.isEmpty ? nil : st.reduce(0, +) / Double(st.count), sleep: sl.isEmpty ? nil : stages)
        }
    }
}

// MARK: - Charts

private func bucketTitle(_ d: Date, _ p: TrendPeriod) -> String {
    switch p {
    case .halfYear: "Week of " + d.formatted(.dateTime.month(.abbreviated).day())
    case .year: d.formatted(.dateTime.month(.wide).year())
    default: d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

private func xAxis(_ p: TrendPeriod) -> some AxisContent {
    AxisMarks(values: p == .week ? .stride(by: .day) : p == .month ? .stride(by: .day, count: 7)
                      : p == .halfYear ? .stride(by: .month) : .stride(by: .month)) { _ in
        AxisGridLine().foregroundStyle(.clear)
        switch p {
        case .week: AxisValueLabel(format: .dateTime.weekday(.abbreviated))
        case .month: AxisValueLabel(format: .dateTime.month(.abbreviated).day())
        case .halfYear: AxisValueLabel(format: .dateTime.month(.abbreviated))
        default: AxisValueLabel(format: .dateTime.month(.narrow))
        }
    }
}

private struct StepsTrend: View {
    let buckets: [Bucket]
    let period: TrendPeriod
    let average: Double?
    let yMax: Double
    let domain: (start: Date, end: Date)
    @State private var selected: Date?

    var body: some View {
        let sel = selected.flatMap { s in buckets.last { $0.start <= s && $0.steps != nil } }
        VStack(alignment: .leading, spacing: 6) {
            Text("STEPS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((sel?.steps ?? average).map { Int($0).formatted() } ?? "—")
                    .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(sel.map { bucketTitle($0.start, period) } ?? "daily average").foregroundStyle(.secondary)
            }
            Chart {
                ForEach(buckets.filter { $0.steps != nil }) { b in
                    BarMark(x: .value("Date", b.start, unit: period.bucket), y: .value("Steps", b.steps!), width: .ratio(0.7))
                        .foregroundStyle(Palette.series1.opacity(sel == nil || sel?.id == b.id ? 1 : 0.4))
                        .cornerRadius(3)
                }
                if let average, sel == nil {
                    RuleMark(y: .value("Average", average))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXScale(domain: domain.start...domain.end)
            .chartYScale(domain: 0...yMax * 1.05)
            .chartXSelection(value: $selected)
            .chartXAxis { xAxis(period) }
            .chartYAxis { AxisMarks(position: .trailing) { AxisGridLine(); AxisValueLabel() } }
            .frame(height: 170)
        }
    }
}

private struct SleepTrend: View {
    let buckets: [Bucket]
    let period: TrendPeriod
    let average: Double?      // minutes
    let yMax: Double          // minutes
    let domain: (start: Date, end: Date)
    @State private var selected: Date?

    private static let stack: [Stage] = [.deep, .light, .rem, .other]

    var body: some View {
        let sel = selected.flatMap { s in buckets.last { $0.start <= s && $0.sleep != nil } }
        let present = Self.stack.filter { s in buckets.contains { ($0.sleep?[s] ?? 0) > 0 } }
        VStack(alignment: .leading, spacing: 6) {
            Text("TIME ASLEEP").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((sel?.asleep ?? average).map(formatHM) ?? "—")
                    .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(sel.map { bucketTitle($0.start, period) } ?? "nightly average").foregroundStyle(.secondary)
            }
            Chart {
                ForEach(buckets.filter { $0.sleep != nil }) { b in
                    ForEach(present) { s in
                        BarMark(x: .value("Date", b.start, unit: period.bucket), y: .value("Hours", (b.sleep![s] ?? 0) / 60), width: .ratio(0.7))
                            .foregroundStyle(by: .value("Stage", s.label))
                            .opacity(sel == nil || sel?.id == b.id ? 1 : 0.4)
                    }
                }
                if let average, sel == nil {
                    RuleMark(y: .value("Average", average / 60))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartForegroundStyleScale(domain: present.map(\.label), range: present.map(\.color))
            .chartLegend(position: .top, alignment: .leading)
            .chartXScale(domain: domain.start...domain.end)
            .chartYScale(domain: 0...(yMax / 60) * 1.05)
            .chartXSelection(value: $selected)
            .chartXAxis { xAxis(period) }
            .chartYAxis { AxisMarks(position: .trailing) { v in AxisGridLine(); AxisValueLabel { if let h = v.as(Double.self) { Text("\(Int(h))h") } } } }
            .frame(height: 190)
            if let s = sel?.sleep {
                Text(present.compactMap { st in s[st].map { "\(st.label) \(formatHM($0))" } }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
