import AppKit
import Charts
import SwiftUI

struct ContentView: View {
    @Environment(Store.self) private var store
    @State private var selection: String?
    @State private var approving: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Devices") {
                    ForEach(store.devices) { d in
                        HStack(spacing: 8) {
                            Image(systemName: d.health.symbol).foregroundStyle(d.health.color)
                                .accessibilityLabel(d.health.title)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.label)
                                Text(d.status.heartbeat.map { "…\(d.suffix) · \($0.formatted(.relative(presentation: .named)))" } ?? "…\(d.suffix)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(d.id)
                        .contextMenu { Button("Copy UID") { copy(d.id) } }
                    }
                }
                if !store.pending.isEmpty {
                    Section("Waiting for approval") {
                        ForEach(store.pending, id: \.self) { uid in
                            HStack {
                                Label("…\(uid.suffix(8))", systemImage: "hourglass")
                                    .monospaced().foregroundStyle(.secondary)
                                Spacer()
                                Button("Approve…") { approving = uid }
                                    .controlSize(.small).buttonStyle(.borderedProminent)
                            }
                            .help("Full UID: \(uid)")
                            .contextMenu {
                                Button("Approve…") { approving = uid }
                                Button("Copy UID") { copy(uid) }
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            switch store.access {
            case .unconfigured:
                ContentUnavailableView("Not configured", systemImage: "gearshape.2",
                                       description: Text("This build has no Firebase sign-in settings. Rebuild with mac/config.json (see mac/config.example.json)."))
            case .needsSignIn, .signingIn:
                SignInView()
            case .notAdmin:
                NotAdminView()
            case .ready:
                dataDetail
            }
        }
        .sheet(item: Binding(get: { approving.map(PendingID.init) }, set: { approving = $0?.id })) { p in
            ApproveSheet(uid: p.id)
        }
        .toolbar {
            ToolbarItem {
                if store.loading { ProgressView().controlSize(.small) }
            }
            ToolbarItem {
                Button { Task { await store.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh (⌘R)")
            }
        }
        .navigationSubtitle(store.pulledAt.map { "\(store.projectId) · updated \($0.formatted(date: .omitted, time: .shortened))" } ?? store.projectId)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Coming back to the app: reload if the data is more than a minute old.
            if (store.pulledAt.map { Date().timeIntervalSince($0) > 60 } ?? true) { Task { await store.refresh() } }
        }
        .onChange(of: store.devices.map(\.id)) { _, ids in
            if selection == nil || !ids.contains(selection!) { selection = ids.first }
        }
        .task {
            // Auto-refresh every 5 minutes while the window is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                await store.refresh()
            }
        }
    }

    @ViewBuilder private var dataDetail: some View {
        if let error = store.error {
            ContentUnavailableView("Couldn't load data", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if let device = store.devices.first(where: { $0.id == selection }) ?? store.devices.first {
            DeviceDetail(device: device)
        } else if store.loading {
            ProgressView("Loading…")
        } else {
            ContentUnavailableView("No approved devices", systemImage: "iphone.slash",
                                   description: Text("Approve a phone by creating devices/{uid} in Firestore."))
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct PendingID: Identifiable { let id: String }

/// Approve a waiting phone: match the Phone ID shown on the phone, give it a label, create devices/{uid}.
struct ApproveSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let uid: String
    @State private var label = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Approve this phone?").font(.title2.bold())
            Text("Check that the phone's FitMesh screen shows this Phone ID:").foregroundStyle(.secondary)
            Text(String(uid.suffix(8)))
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            TextField("Name (e.g. Mom)", text: $label)
                .textFieldStyle(.roundedBorder)
            Text("It will share steps and sleep. You can pause it later.").font(.caption).foregroundStyle(.secondary)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.critical).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    working = true
                    Task {
                        error = await store.approve(uid: uid, label: label)
                        working = false
                        if error == nil { dismiss() }
                    }
                } label: { working ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("Approve")) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(label.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

struct SignInView: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(spacing: 18) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon).resizable().frame(width: 96, height: 96)
            }
            Text("FitMesh").font(.largeTitle.bold())
            Text("Sign in with the Google account that organizes your family's FitMesh.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            if store.access == .signingIn {
                ProgressView("Finish signing in in your browser…").padding(.top, 4)
            } else {
                Button { Task { await store.signIn() } } label: {
                    Label("Sign in with Google", systemImage: "person.crop.circle.badge.checkmark")
                        .frame(minWidth: 220)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            if let error = store.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Palette.critical).font(.callout).frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NotAdminView: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("This account isn't the FitMesh admin", systemImage: "lock.fill").font(.title2.bold())
            Text("Signed in as \(store.account?.email ?? "a Google account"). The Firestore rules only let the admin UID read data.")
                .foregroundStyle(.secondary)
            if let uid = store.account?.uid {
                GroupBox {
                    HStack {
                        Text(uid).monospaced().textSelection(.enabled)
                        Spacer()
                        Button("Copy UID") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(uid, forType: .string)
                        }
                    }
                }
            }
            Text("To make this account the admin, put this UID in place of ADMIN_UID in firestore.rules, publish the rules, then refresh (⌘R).")
                .font(.callout)
            HStack {
                Button("Refresh") { Task { await store.refresh() } }.keyboardShortcut("r")
                Button("Use another account") { Task { await store.signOut() } }
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DeviceDetail: View {
    let device: DeviceData

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    Text(device.label).font(.largeTitle.bold())
                    Label(device.health.title, systemImage: device.health.symbol)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(device.health.color)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(device.health.color.opacity(0.12), in: Capsule())
                    Spacer()
                    Text(device.id).font(.caption).monospaced().foregroundStyle(.secondary).textSelection(.enabled)
                }
                StatusTiles(device: device)
                StepsCard(steps: device.steps)
                SleepCard(nights: device.nights)
                Text("Read-only view of Firestore. Missing days are gaps, never zero. Sleep stages are estimates from the source app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
        }
    }
}

// MARK: - Status

struct StatusTiles: View {
    let device: DeviceData
    private var s: DeviceStatus { device.status }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
            Tile(title: "Sharing") {
                StatusLabel(ok: device.enabled, okText: "On", badText: "Paused", badIcon: "pause.circle.fill", badColor: Palette.warning)
            } detail: { Text(device.metrics.joined(separator: " · ")) }
            Tile(title: "Last upload") { Text(relative(s.lastSuccessfulUpload)) } detail: { Text(absolute(s.lastSuccessfulUpload)) }
            Tile(title: "Heartbeat") {
                if case .stale = device.health {
                    Label(relative(s.heartbeat), systemImage: "clock.badge.exclamationmark.fill").foregroundStyle(Palette.warning)
                } else {
                    Text(relative(s.heartbeat))
                }
            } detail: {
                Text("\(s.trigger ?? "—") · v\(s.version ?? "?") · HC \(s.hcStatus ?? "?")")
            }
            Tile(title: "Last problem") {
                if let e = s.lastError {
                    StatusLabel(ok: false, okText: "", badText: e, badIcon: "exclamationmark.triangle.fill", badColor: Palette.critical)
                } else {
                    StatusLabel(ok: true, okText: "None", badText: "", badIcon: "", badColor: .clear)
                }
            } detail: { Text(s.lastError != nil ? absolute(s.lastErrorAt) : " ") }
            Tile(title: "Permissions") {
                VStack(alignment: .leading, spacing: 2) {
                    HStack { perm("Steps", s.steps); perm("Sleep", s.sleep) }
                    HStack { perm("Background", s.background); perm("History", s.history) }
                }.font(.callout)
            } detail: { EmptyView() }
        }
    }

    private func perm(_ name: String, _ on: Bool) -> some View {
        Label(name, systemImage: on ? "checkmark" : "xmark")
            .foregroundStyle(on ? Color.primary : Palette.critical)
    }
    private func relative(_ d: Date?) -> String { d.map { $0.formatted(.relative(presentation: .named)) } ?? "never" }
    private func absolute(_ d: Date?) -> String { d.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—" }
}

struct StatusLabel: View {
    let ok: Bool, okText: String, badText: String, badIcon: String, badColor: Color
    var body: some View {
        Label {
            Text(ok ? okText : badText)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : badIcon).foregroundStyle(ok ? Palette.good : badColor)
        }
    }
}

struct Tile<Value: View, Detail: View>: View {
    let title: String
    @ViewBuilder let value: Value
    @ViewBuilder let detail: Detail
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            value.font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            detail.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }
}

struct Card<Content: View>: View {
    let title: String
    let hero: String?
    let subtitle: String?
    @Binding var showTable: Bool
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.headline)
                if let hero { Text(hero).font(.title2.weight(.semibold)) }
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Picker("", selection: $showTable) {
                    Text("Chart").tag(false); Text("Table").tag(true)
                }.pickerStyle(.segmented).fixedSize().labelsHidden()
            }
            content
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }
}

// MARK: - Steps

struct StepsCard: View {
    let steps: [StepDay]
    @State private var showTable = false
    @State private var selectedDay: Date?

    private var domain: ClosedRange<Date> {
        let cal = Calendar.current
        let last = cal.startOfDay(for: steps.last?.day ?? Date())
        let first = cal.date(byAdding: .day, value: -13, to: last)!
        return first...cal.date(byAdding: .day, value: 1, to: last)!
    }
    private var selected: StepDay? {
        guard let selectedDay else { return nil }
        return steps.first { Calendar.current.isDate($0.day, inSameDayAs: selectedDay) }
    }

    var body: some View {
        let latest = steps.last
        Card(title: "Steps",
             hero: latest.map { $0.count.formatted() },
             subtitle: latest.map { "on \($0.day.formatted(.dateTime.weekday(.wide).day())) · \(steps.count) days uploaded" },
             showTable: $showTable) {
            if steps.isEmpty {
                Text("No steps uploaded yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else if showTable {
                Table(steps.reversed()) {
                    TableColumn("Date", value: \.date)
                    TableColumn("Steps") { Text($0.count.formatted()).monospacedDigit() }
                    TableColumn("Zone", value: \.zone)
                    TableColumn("Fetched") { Text($0.fetchedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—") }
                }
                .frame(minHeight: 240)
            } else {
                Chart {
                    ForEach(steps) { d in
                        BarMark(x: .value("Day", d.day, unit: .day), y: .value("Steps", d.count), width: .ratio(0.6))
                            .foregroundStyle(Palette.series1)
                            .cornerRadius(4)
                            .opacity(selected == nil || selected?.id == d.id ? 1 : 0.55)
                    }
                    if let s = selected {
                        RuleMark(x: .value("Day", s.day, unit: .day))
                            .foregroundStyle(Color.secondary.opacity(0.25))
                            .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.day.formatted(.dateTime.weekday(.abbreviated).day().month())).font(.caption.bold())
                                    Text("\(s.count.formatted()) steps").font(.caption)
                                }
                                .padding(6)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            }
                    }
                }
                .chartXScale(domain: domain)
                .chartXSelection(value: $selectedDay)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) {
                        AxisGridLine().foregroundStyle(.clear)
                        AxisValueLabel(format: .dateTime.weekday(.narrow).day(), centered: true)
                    }
                }
                .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel() } }
                .frame(height: 220)
            }
        }
    }
}

// MARK: - Sleep

struct SleepCard: View {
    let nights: [Night]
    @State private var showTable = false
    @State private var selectedLabel: String?
    @AppStorage("sleepTimeline") private var timeline = false

    private var shown: [Night] { Array(nights.prefix(14)) }
    private var stagesPresent: [Stage] { Stage.allCases.filter { s in shown.contains { ($0.minutes[s] ?? 0) > 0 } } }
    private var focus: Night? { shown.first { $0.label == selectedLabel } ?? shown.first }

    var body: some View {
        Card(title: "Sleep",
             hero: shown.first.map { formatHM($0.asleepMinutes) },
             subtitle: shown.first.map { "asleep, night ending \($0.end.formatted(.dateTime.weekday(.wide).day()))" },
             showTable: $showTable) {
            if shown.isEmpty {
                Text("No sleep sessions uploaded yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else if showTable {
                Table(shown) {
                    TableColumn("Night ending") { Text($0.end.formatted(date: .abbreviated, time: .omitted)) }
                    TableColumn("In bed") { Text("\($0.start.formatted(date: .omitted, time: .shortened)) → \($0.end.formatted(date: .omitted, time: .shortened))") }
                    TableColumn("Deep") { Text(cell($0, .deep)).monospacedDigit() }
                    TableColumn("Light") { Text(cell($0, .light)).monospacedDigit() }
                    TableColumn("REM") { Text(cell($0, .rem)).monospacedDigit() }
                    TableColumn("Awake") { Text(cell($0, .awake)).monospacedDigit() }
                    TableColumn("Asleep") { Text(formatHM($0.asleepMinutes)).monospacedDigit() }
                    TableColumn("Source") { Text($0.source) }
                }
                .frame(minHeight: 260)
            } else {
                Picker("View", selection: $timeline) {
                    Text("Totals").tag(false); Text("Timeline").tag(true)
                }
                .pickerStyle(.segmented).fixedSize().labelsHidden()
                if timeline {
                    SleepTimeline(nights: shown, stages: stagesPresent)
                } else {
                Chart {
                    ForEach(shown) { n in
                        ForEach(n.segments) { seg in
                            BarMark(xStart: .value("From", seg.fromHours), xEnd: .value("To", seg.toHours),
                                    y: .value("Night", n.label), height: .fixed(18))
                                .foregroundStyle(by: .value("Stage", seg.stage.label))
                                .cornerRadius(3)
                                .opacity(selectedLabel == nil || selectedLabel == n.label ? 1 : 0.5)
                        }
                    }
                }
                .chartForegroundStyleScale(domain: stagesPresent.map(\.label), range: stagesPresent.map(\.color))
                .chartLegend(position: .top, alignment: .leading)
                .chartXAxis {
                    AxisMarks(values: .stride(by: 2)) { v in
                        AxisGridLine()
                        AxisValueLabel { if let h = v.as(Double.self) { Text("\(Int(h))h") } }
                    }
                }
                .chartYAxis { AxisMarks { AxisValueLabel() } }
                .chartYSelection(value: $selectedLabel)
                .frame(height: CGFloat(shown.count) * 28 + 50)

                if let n = focus { NightBreakdown(night: n) }
                }
            }
        }
    }

    private func cell(_ n: Night, _ s: Stage) -> String { (n.minutes[s] ?? 0) > 0 ? formatHM(n.minutes[s]!) : "–" }
}

struct NightBreakdown: View {
    let night: Night
    var body: some View {
        HStack(spacing: 16) {
            Text(night.end.formatted(.dateTime.weekday(.wide).day().month())).font(.callout.bold())
            Text("\(night.start.formatted(date: .omitted, time: .shortened)) → \(night.end.formatted(date: .omitted, time: .shortened))")
                .foregroundStyle(.secondary)
            ForEach(Stage.allCases.filter { (night.minutes[$0] ?? 0) > 0 }) { s in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 10, height: 10)
                    Text("\(s.label)\(s.isNonREM ? " (NREM)" : "") \(formatHM(night.minutes[s]!))")
                }
            }
            Spacer()
            Text(night.source).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

// MARK: - Sleep timeline (hypnogram rows)

/// One row per night on a shared clock axis (hours since 18:00 the evening before waking), each stage
/// segment drawn at its real time. Hover a segment for its stage, time range and duration.
struct SleepTimeline: View {
    let nights: [Night]
    let stages: [Stage]
    @State private var hovered: (night: Night, seg: TimedStage)?

    private var domain: ClosedRange<Double> {
        let lo = nights.flatMap { n in n.timeline.map { n.hours($0.start) } }.min() ?? 3
        let hi = nights.flatMap { n in n.timeline.map { n.hours($0.end) } }.max() ?? 15
        return max(0, (lo - 0.5).rounded(.down))...min(24, (hi + 0.5).rounded(.up))
    }

    private func clock(_ h: Double) -> String { String(format: "%02d:00", (18 + Int(h)) % 24) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(nights) { n in
                    ForEach(n.timeline) { seg in
                        BarMark(xStart: .value("Start", n.hours(seg.start)), xEnd: .value("End", n.hours(seg.end)),
                                y: .value("Night", n.label), height: .fixed(20))
                            .foregroundStyle(by: .value("Stage", seg.stage.label))
                            .opacity(hovered == nil || hovered?.seg.id == seg.id ? 1 : 0.55)
                    }
                }
            }
            .chartForegroundStyleScale(domain: stages.map(\.label), range: stages.map(\.color))
            .chartLegend(position: .top, alignment: .leading)
            .chartXScale(domain: domain)
            .chartXAxis {
                AxisMarks(values: .stride(by: 1)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let h = v.as(Double.self), Int(h) % 2 == 0 { Text(clock(h)) } }
                }
            }
            .chartYAxis { AxisMarks { AxisValueLabel() } }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let p) = phase, let frame = proxy.plotFrame else { hovered = nil; return }
                            let origin = geo[frame].origin
                            guard let x: Double = proxy.value(atX: p.x - origin.x),
                                  let label: String = proxy.value(atY: p.y - origin.y),
                                  let night = nights.first(where: { $0.label == label }),
                                  let seg = night.timeline.first(where: { night.hours($0.start) <= x && x < night.hours($0.end) })
                            else { hovered = nil; return }
                            hovered = (night, seg)
                        }
                }
            }
            .frame(height: CGFloat(nights.count) * 30 + 50)

            Group {
                if let h = hovered {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(h.seg.stage.color).frame(width: 10, height: 10)
                        Text("\(h.seg.stage.label)\(h.seg.stage.isNonREM ? " (non-REM)" : "")").bold()
                        Text("\(h.seg.start.formatted(date: .omitted, time: .shortened)) → \(h.seg.end.formatted(date: .omitted, time: .shortened)) · \(formatHM(h.seg.minutes))")
                        Text("· night ending \(h.night.end.formatted(.dateTime.weekday(.abbreviated).day()))").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Hover a segment for its stage and time. Rows run from evening to the next morning.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }
}
