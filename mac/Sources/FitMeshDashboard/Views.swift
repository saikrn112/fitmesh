import AppKit
import Charts
import SwiftUI

struct ContentView: View {
    @Environment(Store.self) private var store
    @State private var selection: String? = ContentView.summaryTag
    static let summaryTag = "summary"
    static let bloodworkTag = "bloodwork"
    @State private var approving: String?
    @State private var addingPhone = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Summary", systemImage: "square.grid.2x2").tag(Self.summaryTag)
                Label("Bloodwork", systemImage: "drop").tag(Self.bloodworkTag)
                Section("Devices") {
                    ForEach(store.visibleDevices) { d in
                        HStack(spacing: 8) {
                            Image(systemName: d.health.symbol).foregroundStyle(d.health.color)
                                .accessibilityLabel(d.health.title)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.label)
                                Text(Self.syncLine(d))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                        .help("UID …\(d.suffix). Synced = last successful upload; checked in = last time the app ran.")
                        .tag(d.id)
                        .contextMenu {
                            Button("Copy UID") { copy(d.id) }
                            Button("Hide from dashboard") { store.hidden.insert(d.id) }
                        }
                    }
                }
                if !store.hiddenDevices.isEmpty {
                    Section("Hidden") {
                        ForEach(store.hiddenDevices) { d in
                            HStack {
                                Text(d.label).foregroundStyle(.secondary)
                                Spacer()
                                Button("Show") { store.hidden.remove(d.id) }.controlSize(.small)
                            }
                            .selectionDisabled()
                        }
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
        .sheet(isPresented: $addingPhone) { AddPhoneSheet() }
        .toolbar {
            ToolbarItem {
                Button { addingPhone = true } label: { Label("Add phone", systemImage: "plus") }
                    .help("Add a family member's phone")
            }
            ToolbarItem {
                if store.loading { ProgressView().controlSize(.small) }
            }
            ToolbarItem {
                Button { Task { await store.refresh(full: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh (⌘R)")
            }
        }
        .navigationSubtitle(store.pulledAt.map { "\(store.projectId) · updated \($0.formatted(date: .omitted, time: .shortened))" } ?? store.projectId)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Coming back to the app: reload if the data is more than a minute old.
            if (store.pulledAt.map { Date().timeIntervalSince($0) > 60 } ?? true) { Task { await store.refresh() } }
        }
        .onChange(of: store.visibleDevices.map(\.id)) { _, ids in
            if selection != Self.summaryTag, selection != Self.bloodworkTag, selection == nil || !ids.contains(selection!) { selection = Self.summaryTag }
        }
        .task {
            // Auto-refresh every 2 minutes while the window is open (incremental, a few reads each).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                await store.refresh()
            }
        }
    }

    @ViewBuilder private var dataDetail: some View {
        if let error = store.error {
            ContentUnavailableView("Couldn't load data", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if selection == Self.summaryTag, !store.visibleDevices.isEmpty {
            SummaryView()
        } else if selection == Self.bloodworkTag, !store.visibleDevices.isEmpty {
            BloodworkView()
        } else if let device = store.visibleDevices.first(where: { $0.id == selection }) ?? store.visibleDevices.first {
            DeviceDetail(device: device).id(device.id)
        } else if store.loading {
            ProgressView("Loading…")
        } else {
            ContentUnavailableView("No approved devices", systemImage: "iphone.slash",
                                   description: Text("Approve a phone by creating devices/{uid} in Firestore."))
        }
    }

    /// "Synced 9:42 PM · checked in 5 min ago" (date added when the sync isn't from today).
    static func syncLine(_ d: DeviceData) -> String {
        var parts: [String] = []
        if let up = d.status.lastSuccessfulUpload {
            let cal = Calendar.current
            // Always say which day: "today 7:29 AM", "yesterday 9:10 PM", "Sat 13 Dec 7:29 AM".
            let time = up.formatted(date: .omitted, time: .shortened)
            let when = cal.isDateInToday(up) ? "today \(time)"
                : cal.isDateInYesterday(up) ? "yesterday \(time)"
                : up.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " \(time)"
            parts.append("Synced \(when)")
        } else {
            parts.append("Not synced yet")
        }
        if let hb = d.status.heartbeat { parts.append("checked in \(hb.formatted(.relative(presentation: .named)))") }
        return parts.joined(separator: " · ")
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
    @Environment(Store.self) private var store
    let device: DeviceData
    /// Last day shown (inclusive); the charts show the 14 days ending here.
    @State private var windowEnd = Calendar.current.startOfDay(for: Date())

    private func shift(_ days: Int) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        windowEnd = min(today, cal.date(byAdding: .day, value: days, to: windowEnd)!)
        let from = cal.date(byAdding: .day, value: -13, to: windowEnd)!
        Task { await store.ensureHistory(uid: device.id, from: from) }
    }

    private var pager: some View {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -13, to: windowEnd)!
        let atToday = cal.isDateInToday(windowEnd)
        return HStack(spacing: 10) {
            Button { shift(-14) } label: { Label("Earlier", systemImage: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
            Text("\(start.formatted(.dateTime.day().month(.abbreviated))) – \(windowEnd.formatted(.dateTime.day().month(.abbreviated).year()))")
                .font(.callout.weight(.medium)).monospacedDigit().frame(minWidth: 170)
            Button { shift(14) } label: { Label("Later", systemImage: "chevron.right") }
                .labelStyle(.titleAndIcon).disabled(atToday)
                .keyboardShortcut(.rightArrow, modifiers: [.command])
            if !atToday { Button("Today") { windowEnd = cal.startOfDay(for: Date()) } }
            Spacer()
        }
        .controlSize(.regular)
    }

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
                pager
                StepsCard(steps: device.steps, windowEnd: windowEnd)
                SleepCard(nights: device.nights, windowEnd: windowEnd)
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
                if let e = s.lastError, e != "NOT_APPROVED" || !device.enabled {
                    StatusLabel(ok: false, okText: "", badText: DeviceHealth.describe(e), badIcon: "exclamationmark.triangle.fill", badColor: Palette.critical)
                } else {
                    StatusLabel(ok: true, okText: "None", badText: "", badIcon: "", badColor: .clear)
                }
            } detail: { Text(s.lastError != nil ? absolute(s.lastErrorAt) + (s.lastErrorDetail.map { " · \($0)" } ?? "") : " ") }
            Tile(title: "Data freshness") {
                VStack(alignment: .leading, spacing: 2) {
                    freshness("Steps", s.stepsNewestAt, staleAfter: DeviceHealth.watchStaleAfter)
                    freshness("Sleep", s.sleepNewestAt, staleAfter: 36 * 3600)
                }.font(.callout)
            } detail: { Text("newest data from the watch") }
            Tile(title: "Background runs") {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Last run: \(s.lastRunAt.map { $0.formatted(.relative(presentation: .named)) } ?? "not reported")\(s.lastRunResult.map { " · \(DeviceHealth.describe($0 == "OK" ? "OK" : $0))" } ?? "")",
                          systemImage: "clock.arrow.circlepath")
                    if let n = s.interruptedCount, n > 0 {
                        Label("Killed by phone: \(n)×\(s.lastInterruptedAt.map { ", last \($0.formatted(.relative(presentation: .named)))" } ?? "")",
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    }
                    if let b = s.standbyBucket {
                        let slow = b == "RARE" || b == "RESTRICTED"
                        Label("Android priority: \(b.lowercased().replacingOccurrences(of: "_", with: " "))\(slow ? " (runs delayed)" : "")",
                              systemImage: slow ? "tortoise.fill" : "hare")
                            .foregroundStyle(slow ? Palette.warning : Color.primary)
                    }
                }.font(.callout)
            } detail: { EmptyView() }
            Tile(title: "Phone settings") {
                VStack(alignment: .leading, spacing: 2) {
                    setting("Battery unrestricted", s.batteryUnrestricted)
                    setting("Not paused if unused", s.hibernationExempt)
                    setting("Notifications", s.notificationsAllowed)
                }.font(.callout)
            } detail: { EmptyView() }
            Tile(title: preApproval ? "Permissions (before approval)" : "Permissions") {
                VStack(alignment: .leading, spacing: 2) {
                    HStack { perm("Steps", s.steps); perm("Sleep", s.sleep) }
                    HStack { perm("Background", s.background); perm("History", s.history) }
                }.font(.callout)
            } detail: { EmptyView() }
        }
    }

    private func freshness(_ name: String, _ d: Date?, staleAfter: TimeInterval) -> some View {
        let stale = d.map { Date().timeIntervalSince($0) > staleAfter } ?? false
        return Label("\(name): \(d.map { $0.formatted(.relative(presentation: .named)) } ?? "not reported")",
                     systemImage: stale ? "exclamationmark.triangle.fill" : "clock")
            .foregroundStyle(stale ? Palette.warning : (d == nil ? Color.secondary : Color.primary))
    }

    /// nil = this phone's app version doesn't report it yet.
    private func setting(_ name: String, _ ok: Bool?) -> some View {
        Label(name, systemImage: ok == nil ? "questionmark" : (ok! ? "checkmark" : "xmark"))
            .foregroundStyle(ok == nil ? Color.secondary : (ok! ? Color.primary : Palette.critical))
    }

    /// The phone's last report is from before approval, so its permission flags may be outdated.
    private var preApproval: Bool { device.enabled && s.lastError == "NOT_APPROVED" }

    private func perm(_ name: String, _ on: Bool) -> some View {
        Label(name, systemImage: on ? "checkmark" : "xmark")
            .foregroundStyle(on ? Color.primary : (preApproval ? Color.secondary : Palette.critical))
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
    let windowEnd: Date
    @State private var showTable = false
    @State private var selectedDay: Date?

    private var domain: ClosedRange<Date> {
        let cal = Calendar.current
        let last = cal.startOfDay(for: windowEnd)
        let first = cal.date(byAdding: .day, value: -13, to: last)!
        return first...cal.date(byAdding: .day, value: 1, to: last)!
    }
    /// Only the 14 visible days go to the chart (the backfill can hold years; drawing them all is
    /// slow and Swift Charts doesn't clip marks outside the domain).
    private var recent: [StepDay] { let d = domain; return steps.filter { d.contains($0.day) } }
    var body: some View {
        let recent = recent
        let selected = selectedDay.flatMap { sd in recent.first { Calendar.current.isDate($0.day, inSameDayAs: sd) } }
        let latest = steps.last
        let isToday = latest.map { Calendar.current.isDateInToday($0.day) } ?? false
        let yesterday = steps.last { Calendar.current.isDateInYesterday($0.day) }
        Card(title: "Steps",
             hero: latest.map { $0.count.formatted() },
             subtitle: latest.map { l in
                 isToday ? "today so far" + (yesterday.map { " · yesterday \($0.count.formatted())" } ?? "")
                         : "on \(l.day.formatted(.dateTime.weekday(.wide).day()))"
             },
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
                    ForEach(recent) { d in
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
                .clipped()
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
