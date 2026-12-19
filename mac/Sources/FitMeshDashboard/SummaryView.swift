import SwiftUI

/// One day for everyone at a glance: per person, that day's steps and the night that ended that
/// morning (18:00 → 18:00 window, same as the device view). Days page horizontally like Health's
/// cards: swipe with the trackpad, ⌘← / ⌘→, or click the neighbouring card peeking at the edge.
struct SummaryView: View {
    @Environment(Store.self) private var store
    @State private var current: Date?
    private static let historyDays = 730

    private var today: Date { Calendar.current.startOfDay(for: Date()) }
    private var days: [Date] {
        let cal = Calendar.current, t = today
        return (0..<Self.historyDays).reversed().map { cal.date(byAdding: .day, value: -$0, to: t)! }
    }
    private var shown: Date { current ?? today }

    private func go(_ delta: Int) {
        let cal = Calendar.current
        let target = cal.date(byAdding: .day, value: delta, to: shown)!
        guard target <= today, target >= days.first! else { return }
        withAnimation(.snappy) { current = target }
    }

    @AppStorage("summaryPeriod") private var periodRaw = TrendPeriod.day.rawValue

    var body: some View {
        let period = TrendPeriod(rawValue: periodRaw) ?? .day
        VStack(spacing: 0) {
            Picker("Period", selection: $periodRaw) {
                ForEach(TrendPeriod.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
            .padding(.top, 14)
            if period == .day { dayBody } else { TrendsView(period: period) }
        }
    }

    private var dayBody: some View {
        let devices = store.visibleDevices
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                header
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(days, id: \.self) { day in
                            DayPage(day: day, devices: devices)
                                .containerRelativeFrame(.horizontal)
                                .contentShape(Rectangle())
                                .onTapGesture { if day != shown { withAnimation(.snappy) { current = day } } }
                                .scrollTransition(.interactive) { c, phase in
                                    c.opacity(phase.isIdentity ? 1 : 0.45).scaleEffect(phase.isIdentity ? 1 : 0.97)
                                }
                                .id(day)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $current)
                .defaultScrollAnchor(.trailing)
                .contentMargins(.horizontal, 36, for: .scrollContent)
                .scrollIndicators(.never)
                Text("Sleep shows the night that ended that morning (18:00 the evening before → 18:00), naps included. Missing data is shown as missing, never zero.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 36)
            }
            .padding(.vertical, 20)
        }
        .onAppear { if current == nil { current = today } }
        .onChange(of: current) { _, day in
            guard let day else { return }
            let from = Calendar.current.date(byAdding: .day, value: -8, to: day)!
            for d in devices { Task { await store.ensureHistory(uid: d.id, from: from) } }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(Self.title(for: shown)).font(.largeTitle.bold())
            Spacer()
            if shown != today { Button("Today") { withAnimation(.snappy) { current = today } } }
            ControlGroup {
                Button { go(-1) } label: { Label("Previous day", systemImage: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                Button { go(1) } label: { Label("Next day", systemImage: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                    .disabled(shown >= today)
            }
            .fixedSize()
        }
        .padding(.horizontal, 36)
    }

    static func title(for day: Date) -> String {
        let cal = Calendar.current
        let date = day.formatted(.dateTime.month(.abbreviated).day())
        if cal.isDateInToday(day) { return "Today, \(date)" }
        if cal.isDateInYesterday(day) { return "Yesterday, \(date)" }
        return day.formatted(.dateTime.weekday(.wide)) + ", " + date
    }
}

/// One day's page: a card per person.
private struct DayPage: View {
    let day: Date
    let devices: [DeviceData]
    var body: some View {
        if devices.isEmpty {
            ContentUnavailableView("No approved devices", systemImage: "iphone.slash")
        } else {
            let sleeps = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, PersonDayCard.sleep(for: $0, day: day)) })
            let axis = Hypnogram.axis(for: sleeps.values.compactMap { $0 }.flatMap(\.timeline))
            // Side by side (2 per row) so everyone's sleep charts share one clock axis and line up.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: min(2, devices.count)),
                      spacing: 14) {
                ForEach(devices) { PersonDayCard(device: $0, day: day, sleep: sleeps[$0.id] ?? nil, axis: axis) }
            }
        }
    }
}

private struct PersonDayCard: View {
    @Environment(Store.self) private var store
    let device: DeviceData
    let day: Date
    let sleep: SleepDay?
    let axis: (Date, Date)?

    /// The sleep day whose 18:00 → 18:00 window ends on `day`.
    static func sleep(for device: DeviceData, day: Date) -> SleepDay? {
        let cal = Calendar.current
        let ws = cal.date(byAdding: .hour, value: -6, to: day)!   // 18:00 the evening before
        let we = ws.addingTimeInterval(24 * 3600)
        let nights = device.nights.filter { $0.end >= ws && $0.end < we }
        return nights.isEmpty ? nil : SleepDay(id: ws, windowStart: ws, sessions: nights.sorted { $0.start < $1.start })
    }

    var body: some View {
        let cal = Calendar.current
        let week = (0..<7).reversed().map { cal.date(byAdding: .day, value: -$0, to: day)! }
        let byDay = Dictionary(device.steps.filter { $0.day >= week[0] && $0.day <= day }.map { (cal.startOfDay(for: $0.day), $0.count) },
                               uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text(device.label).font(.title2.bold())
                Spacer()
                Label(device.health.title, systemImage: device.health.symbol)
                    .font(.caption.weight(.medium)).foregroundStyle(device.health.color)
            }
            StepsDay(week: week, counts: byDay, day: day)
            Divider()
            ChecklistDaySection(device: device, day: day)
            Divider()
            if let sleep, !sleep.timeline.isEmpty, let axis {
                SleepDaySummary(day: sleep, axis: axis,
                                heart: (store.heart[device.id] ?? []).filter { $0.time >= axis.0 && $0.time <= axis.1 })
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel("Time asleep")
                    Text("No sleep recorded").font(.title3).foregroundStyle(.secondary)
                    Text(Calendar.current.isDateInToday(day) ? "Last night's sleep appears after the phone's next sync." : "Nothing was uploaded for this night.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 330, alignment: .topLeading)
            }
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
}

/// Big number for the day plus the 7 days ending on it.
private struct StepsDay: View {
    let week: [Date]
    let counts: [Date: Int]
    let day: Date

    var body: some View {
        let known = week.compactMap { counts[$0] }
        let avg = known.isEmpty ? nil : known.reduce(0, +) / known.count
        let top = max(1, known.max() ?? 1)
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel("Steps")
                if let c = counts[day] {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(c.formatted()).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text(Calendar.current.isDateInToday(day) ? "so far" : "steps").foregroundStyle(.secondary)
                    }
                } else {
                    Text("No data").font(.title3).foregroundStyle(.secondary)
                }
                if let avg { Text("7-day average \(avg.formatted())").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(week, id: \.self) { d in
                    VStack(spacing: 3) {
                        if let c = counts[d] {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Palette.series1.opacity(d == day ? 1 : 0.35))
                                .frame(width: 12, height: max(3, 44 * Double(c) / Double(top)))
                        } else {
                            Circle().fill(Color.secondary.opacity(0.3)).frame(width: 4, height: 4)
                        }
                        Text(d.formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 9)).foregroundStyle(d == day ? .primary : .secondary)
                    }
                    .help(counts[d].map { "\(d.formatted(.dateTime.weekday().day().month())): \($0.formatted()) steps" } ?? "No data")
                }
            }
            .frame(height: 60, alignment: .bottom)
        }
    }
}

/// Time asleep, a Health-style stage chart (one lane per stage) and the stage split.
private struct SleepDaySummary: View {
    let day: SleepDay
    let axis: (Date, Date)
    let heart: [HeartPoint]
    @State private var hovered: TimedStage?
    @State private var hoverBPM: HeartPoint?

    private static let order: [Stage] = [.awake, .rem, .light, .deep, .other]

    var body: some View {
        let t = day.timeline
        let start = t.map(\.start).min()!, end = t.map(\.end).max()!
        let total = t.reduce(0) { $0 + $1.minutes }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel("Time asleep")
                    HoursMinutes(minutes: day.asleepMinutes)
                }
                // In bed = all recorded time (asleep + awake), overlaps counted once; gaps between sessions excluded.
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel("In bed")
                    HoursMinutes(minutes: total, secondary: true)
                }
                .padding(.leading, 20)
                .help("All recorded time, asleep and awake. Gaps between sessions aren't counted.")
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(start.formatted(date: .omitted, time: .shortened)) → \(end.formatted(date: .omitted, time: .shortened))")
                        .font(.callout).monospacedDigit()
                    Text(day.sessions.count > 1 ? "\(day.sessions.count) sessions" : "1 session")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Hypnogram(segments: t, range: axis, heart: heart, hovered: $hovered, hoverBPM: $hoverBPM)
                .frame(height: 150)
            Group {
                if let h = hovered {
                    Text("\(h.stage.label)\(h.stage.isNonREM ? " (non-REM)" : "") · \(h.start.formatted(date: .omitted, time: .shortened)) → \(h.end.formatted(date: .omitted, time: .shortened)) · \(formatHM(h.minutes))"
                         + (hoverBPM.map { " · ♥ \($0.bpm) bpm" } ?? ""))
                } else if let b = hoverBPM {
                    Text("\(b.time.formatted(date: .omitted, time: .shortened)) · ♥ \(b.bpm) bpm · no sleep recorded here")
                } else {
                    Text(heart.isEmpty ? "Hover the chart for details." : "Hover the chart for details. The line is heart rate; a break means the watch recorded none.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption).frame(height: 14)
            StageSplit(minutes: day.minutes, total: total, order: Self.order)
        }
    }
}

private struct HoursMinutes: View {
    let minutes: Double
    var secondary = false
    var body: some View {
        let m = Int(minutes.rounded())
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(m / 60)").font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundStyle(secondary ? .secondary : .primary)
            Text("hr").foregroundStyle(.secondary)
            Text("\(m % 60)").font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundStyle(secondary ? .secondary : .primary).padding(.leading, 4)
            Text("min").foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }
}

/// Lanes top→bottom: Awake, REM, Light, Deep (unspecified sits on the Light lane in grey).
private struct Hypnogram: View {
    let segments: [TimedStage]
    /// Shared across the people on one day so their charts line up.
    let range: (Date, Date)
    let heart: [HeartPoint]
    @Binding var hovered: TimedStage?
    @Binding var hoverBPM: HeartPoint?

    private static let lanes: [Stage] = [.awake, .rem, .light, .deep]
    private static func lane(_ s: Stage) -> Int { s == .other ? 2 : lanes.firstIndex(of: s)! }
    private static let labelWidth: CGFloat = 46
    private static let axisHeight: CGFloat = 16

    /// bpm axis: rounded to 10s around the readings, at least 30 bpm tall.
    static func bpmScale(_ h: [HeartPoint]) -> (Int, Int) {
        let lo = ((h.map(\.bpm).min() ?? 50) - 5) / 10 * 10
        let hi = max(lo + 30, ((h.map(\.bpm).max() ?? 90) + 14) / 10 * 10)
        return (lo, hi)
    }

    /// Whole hours around all the given sleep, at least 4 h; nil if there is none.
    static func axis(for segments: [TimedStage]) -> (Date, Date)? {
        guard let start = segments.map(\.start).min(), let end = segments.map(\.end).max() else { return nil }
        let cal = Calendar.current
        let a = cal.dateInterval(of: .hour, for: start)!.start
        var b = cal.dateInterval(of: .hour, for: end)!.end
        if b.timeIntervalSince(a) < 4 * 3600 { b = a.addingTimeInterval(4 * 3600) }
        return (a, b)
    }
    private var ticks: [Date] {
        let (a, b) = range
        let hours = b.timeIntervalSince(a) / 3600
        let step = hours > 14 ? 4.0 : hours > 8 ? 3.0 : 2.0
        return stride(from: 0.0, through: hours, by: step).map { a.addingTimeInterval($0 * 3600) }
    }

    var body: some View {
        let (a, b) = range
        let span = b.timeIntervalSince(a)
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.lanes) { s in
                    Text(s.label).font(.caption2).foregroundStyle(.secondary)
                        .frame(maxHeight: .infinity, alignment: .center)
                }
                Color.clear.frame(height: Self.axisHeight)
            }
            .frame(width: Self.labelWidth, alignment: .leading)
            GeometryReader { g in
                let w = g.size.width, plotH = g.size.height - Self.axisHeight
                let laneH = plotH / CGFloat(Self.lanes.count)
                let x = { (d: Date) in CGFloat(d.timeIntervalSince(a) / span) * w }
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // Lane separators and hour grid.
                        for i in 1..<Self.lanes.count {
                            let y = CGFloat(i) * laneH
                            ctx.stroke(Path { $0.move(to: .init(x: 0, y: y)); $0.addLine(to: .init(x: w, y: y)) },
                                       with: .color(.secondary.opacity(0.15)), lineWidth: 0.5)
                        }
                        for t in ticks {
                            let tx = x(t)
                            ctx.stroke(Path { $0.move(to: .init(x: tx, y: 0)); $0.addLine(to: .init(x: tx, y: plotH)) },
                                       with: .color(.secondary.opacity(0.15)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        }
                        // Connectors between consecutive stages (only where they touch).
                        for (p, n) in zip(segments, segments.dropFirst()) where abs(n.start.timeIntervalSince(p.end)) < 60 {
                            let la = Self.lane(p.stage), lb = Self.lane(n.stage)
                            guard la != lb else { continue }
                            let cx = x(n.start)
                            let ya = (CGFloat(la) + 0.5) * laneH, yb = (CGFloat(lb) + 0.5) * laneH
                            ctx.stroke(Path { $0.move(to: .init(x: cx, y: ya)); $0.addLine(to: .init(x: cx, y: yb)) },
                                       with: .color(.secondary.opacity(0.22)), lineWidth: 0.75)
                        }
                        // Stage blocks.
                        let barH = laneH * 0.62
                        for s in segments {
                            let x0 = x(s.start), x1 = x(s.end)
                            let bw = max(1.5, x1 - x0)
                            let y = (CGFloat(Self.lane(s.stage)) + 0.5) * laneH - barH / 2
                            let r = Path(roundedRect: CGRect(x: x0, y: y, width: bw, height: barH), cornerRadius: min(4, bw / 2))
                            ctx.fill(r, with: .color(s.stage.color)) // always opaque: no ghosting
                        }
                        // Heart rate over the stages, on its own scale (labels on the right); breaks where the watch
                        // recorded nothing for over 10 minutes.
                        if heart.count > 1 {
                            let (lo, hi) = Self.bpmScale(heart)
                            let y = { (b: Int) in plotH * CGFloat(1 - Double(b - lo) / Double(hi - lo)) }
                            var path = Path()
                            var prev: HeartPoint?
                            for p in heart {
                                let pt = CGPoint(x: x(p.time), y: y(p.bpm))
                                if let q = prev, p.time.timeIntervalSince(q.time) <= 600 { path.addLine(to: pt) } else { path.move(to: pt) }
                                prev = p
                            }
                            ctx.stroke(path, with: .color(.primary.opacity(0.7)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                        }
                        // Hovered block: outlined, nothing else changes.
                        if let h = hovered {
                            let x0 = x(h.start), bw = max(1.5, x(h.end) - x0)
                            let y = (CGFloat(Self.lane(h.stage)) + 0.5) * laneH - barH / 2
                            ctx.stroke(Path(roundedRect: CGRect(x: x0, y: y, width: bw, height: barH).insetBy(dx: -2, dy: -2),
                                            cornerRadius: min(5, bw / 2 + 2)),
                                       with: .color(.primary), lineWidth: 1.5)
                        }
                    }
                    .frame(height: plotH)
                    ForEach(ticks, id: \.self) { t in
                        Text(t.formatted(.dateTime.hour()))
                            .font(.caption2).foregroundStyle(.secondary).fixedSize()
                            .offset(x: min(max(0, x(t) - 2), w - 34), y: plotH + 2)
                    }
                }
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if heart.count > 1 {
                        let (lo, hi) = Self.bpmScale(heart)
                        VStack(alignment: .trailing) {
                            Text("♥ \(hi)"); Spacer(); Text("\(lo)")
                        }
                        .font(.system(size: 9)).foregroundStyle(.secondary).monospacedDigit()
                        .frame(height: plotH).padding(.trailing, 2)
                        .allowsHitTesting(false)
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        let time = a.addingTimeInterval(Double(p.x / w) * span)
                        hoverBPM = heart.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
                            .flatMap { abs($0.time.timeIntervalSince(time)) <= 300 ? $0 : nil }
                        let lane = Int(p.y / laneH)
                        // Prefer the block under the pointer's lane; otherwise whatever covers that time.
                        let atTime = segments.filter { $0.start <= time && $0.end >= time }
                        hovered = atTime.first { Self.lane($0.stage) == lane } ?? atTime.first
                    case .ended:
                        hovered = nil
                        hoverBPM = nil
                    }
                }
            }
        }
    }
}

/// One proportional bar plus minutes and share per stage.
private struct StageSplit: View {
    let minutes: [Stage: Double]
    let total: Double
    let order: [Stage]

    var body: some View {
        let present = order.filter { (minutes[$0] ?? 0) > 0 }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(present) { s in
                        Rectangle().fill(s.color)
                            .frame(width: max(2, (g.size.width - CGFloat(present.count - 1) * 2) * (minutes[s]! / total)))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            HStack(alignment: .top, spacing: 0) {
                ForEach(present) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Circle().fill(s.color).frame(width: 7, height: 7)
                            Text(s.label).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(formatHM(minutes[s]!)).font(.callout.weight(.medium)).monospacedDigit()
                        Text("\(Int((minutes[s]! / total * 100).rounded()))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
