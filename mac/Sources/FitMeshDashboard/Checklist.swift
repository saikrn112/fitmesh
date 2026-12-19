import SwiftUI

/// One checklist item the organizer sets up: a medicine (one or more daily times) or an exercise
/// (daily; an optional reminder time). Stored in devices/{uid}/plan/current.
struct PlanItem: Identifiable, Hashable {
    var id: String = String(UUID().uuidString.prefix(8)).lowercased()
    var kind: String = "medicine"         // "medicine" | "exercise"
    var name: String = ""
    var detail: String = ""               // dose / reps, free text
    var times: [String] = []              // "HH:mm", phone-local

    var isMedicine: Bool { kind == "medicine" }
    var isRoutine: Bool { kind == "routine" }
    var order: Int { kind == "medicine" ? 0 : kind == "exercise" ? 1 : 2 }
    var symbol: String { isMedicine ? "pills" : isRoutine ? "bell" : "figure.walk" }

    init(kind: String) {
        self.kind = kind
        if kind == "medicine" { times = ["08:00"] }
        if kind == "routine" { name = "Charge watch"; detail = "Put it on the charger for an hour"; times = ["19:00"] }
    }

    init?(plain: Any) {
        guard let f = plain as? Fields, let id = f["id"] as? String else { return nil }
        self.id = id
        kind = f["kind"] as? String ?? "medicine"
        name = f["name"] as? String ?? ""
        detail = f["detail"] as? String ?? ""
        times = (f["times"] as? [Any] ?? []).compactMap { $0 as? String }.sorted()
    }

    /// Firestore typed value for this item.
    var typed: Fields {
        ["mapValue": ["fields": [
            "id": ["stringValue": id],
            "kind": ["stringValue": kind],
            "name": ["stringValue": name],
            "detail": ["stringValue": detail],
            "times": ["arrayValue": ["values": times.sorted().map { ["stringValue": $0] }]],
        ] as Fields]]
    }
}

/// An item at one time (or all day). `key` matches the phone's tick keys.
struct ChecklistSlot: Identifiable {
    let item: PlanItem
    let time: String?
    var id: String { key }
    var key: String { time.map { "\(item.id)@\($0)" } ?? item.id }

    static func slots(_ items: [PlanItem]) -> [ChecklistSlot] {
        items.flatMap { i in i.times.isEmpty ? [ChecklistSlot(item: i, time: nil)] : i.times.map { ChecklistSlot(item: i, time: $0) } }
            .sorted { ($0.time ?? "99:99", $0.item.order, $0.item.name) < ($1.time ?? "99:99", $1.item.order, $1.item.name) }
    }

    func date(on day: Date, calendar: Calendar) -> Date? {
        guard let time, let hm = Self.hm(time) else { return nil }
        return calendar.date(bySettingHour: hm.0, minute: hm.1, second: 0, of: day)
    }

    static func hm(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    /// "8:00 AM" from "08:00".
    static func display(_ s: String) -> String {
        guard let (h, m) = hm(s), let d = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) else { return s }
        return d.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Summary section

/// Medicines and exercises for one person on one day: ticked (with time), missed, or still to come.
struct ChecklistDaySection: View {
    @Environment(Store.self) private var store
    let device: DeviceData
    let day: Date
    @State private var editing = false

    var body: some View {
        let items = store.plans[device.id] ?? []
        let slots = ChecklistSlot.slots(items)
        let date = ISO.day.string(from: day)
        let done = store.checks[device.id]?[date] ?? [:]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CHECKLIST").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if !slots.isEmpty {
                    Text("\(slots.filter { done[$0.key] != nil }.count) of \(slots.count) done")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(items.isEmpty ? "Set up…" : "Edit…") { editing = true }.controlSize(.small)
            }
            if slots.isEmpty {
                Text("No medicines or exercises set up yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(slots) { slot in
                    SlotRow(slot: slot, tickedAt: done[slot.key], day: day)
                }
            }
        }
        .sheet(isPresented: $editing) { PlanEditor(device: device, items: items) }
    }
}

private struct SlotRow: View {
    let slot: ChecklistSlot
    let tickedAt: Date?
    let day: Date

    private enum State { case done, missed, upcoming }
    private var state: State {
        if tickedAt != nil { return .done }
        let cal = Calendar.current
        if cal.startOfDay(for: day) < cal.startOfDay(for: Date()) { return .missed }
        if let due = slot.date(on: day, calendar: cal), Date().timeIntervalSince(due) > 2 * 3600 { return .missed }
        return .upcoming
    }

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.good)
            case .missed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(slot.item.isMedicine ? Palette.critical : Palette.warning)
            case .upcoming: Image(systemName: "circle").foregroundStyle(.secondary)
            }
            Image(systemName: slot.item.symbol).foregroundStyle(.secondary).frame(width: 16)
            Text(slot.item.name + (slot.item.detail.isEmpty ? "" : " · \(slot.item.detail)")).lineLimit(1)
            Spacer()
            Group {
                if let t = tickedAt {
                    Text("✓ \(t.formatted(date: .omitted, time: .shortened))")
                } else if state == .missed {
                    Text(slot.time.map { "Due \(ChecklistSlot.display($0)) · not ticked" } ?? "Not ticked")
                } else {
                    Text(slot.time.map { ChecklistSlot.display($0) } ?? "Any time")
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Editor

struct PlanEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let device: DeviceData
    @State var items: [PlanItem]
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(device.label)'s checklist").font(.title2.bold())
            Text("Shows on their phone under Today, with a reminder at each time and a ✓ button on the notification. Times are their phone's local time.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                Section("Medicines") {
                    ForEach($items) { $item in if item.isMedicine { ItemRow(item: $item, onDelete: { remove(item.id) }) } }
                    Button { items.append(PlanItem(kind: "medicine")) } label: { Label("Add medicine", systemImage: "plus") }
                }
                Section("Exercises") {
                    ForEach($items) { $item in if item.kind == "exercise" { ItemRow(item: $item, onDelete: { remove(item.id) }) } }
                    Button { items.append(PlanItem(kind: "exercise")) } label: { Label("Add exercise", systemImage: "plus") }
                }
                Section("Reminders") {
                    ForEach($items) { $item in if item.isRoutine { ItemRow(item: $item, onDelete: { remove(item.id) }) } }
                    Button { items.append(PlanItem(kind: "routine")) } label: { Label("Add reminder (e.g. charge watch)", systemImage: "plus") }
                }
            }
            .frame(minHeight: 340)
            if let error { Text(error).font(.caption).foregroundStyle(Palette.critical) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save") {
                    saving = true
                    Task {
                        let cleaned = items.map { var i = $0; i.name = i.name.trimmingCharacters(in: .whitespaces); return i }.filter { !$0.name.isEmpty }
                        error = await store.savePlan(uid: device.id, items: cleaned)
                        saving = false
                        if error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(saving)
            }
        }
        .padding(22)
        .frame(width: 560, height: 560)
    }

    private func remove(_ id: String) { items.removeAll { $0.id == id } }
}

private struct ItemRow: View {
    @Binding var item: PlanItem
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(item.isMedicine ? "Medicine (e.g. BP tablet)" : item.isRoutine ? "Reminder (e.g. Charge watch)" : "Exercise (e.g. Morning walk)", text: $item.name)
                TextField(item.isMedicine ? "Dose (e.g. 1 tablet after food)" : "Detail (e.g. 20 min, 10 reps)", text: $item.detail)
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless)
                    .help("Remove")
            }
            HStack(spacing: 8) {
                Text(item.isMedicine ? "Times" : "Reminder").font(.caption).foregroundStyle(.secondary)
                ForEach(item.times.indices, id: \.self) { i in
                    HStack(spacing: 2) {
                        DatePicker("", selection: timeBinding(i), displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                        if item.isMedicine ? item.times.count > 1 : true {
                            Button { item.times.remove(at: i) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                    }
                }
                if item.isMedicine || item.times.isEmpty {
                    Button(item.isMedicine ? "Add time" : "Add reminder") { item.times.append(item.isMedicine ? "20:00" : "07:00") }
                        .controlSize(.small)
                }
                if !item.isMedicine && item.times.isEmpty {
                    Text("Once a day, any time").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func timeBinding(_ i: Int) -> Binding<Date> {
        Binding(
            get: {
                let (h, m) = ChecklistSlot.hm(item.times[i]) ?? (8, 0)
                return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date())!
            },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                item.times[i] = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
            })
    }
}
