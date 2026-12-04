import AppKit
import SwiftUI

@main
struct FitMeshDashboardApp: App {
    @State private var store = Store()

    init() {
        // Launched as a bare executable (swift run) there's no bundle to make us a regular app.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("FitMesh") {
            ContentView()
                .environment(store)
                .frame(minWidth: 820, minHeight: 560)
                .task { await store.refresh() }
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await store.refresh(full: true) } }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
        Settings {
            SettingsView().environment(store)
        }
    }
}

struct SettingsView: View {
    @Environment(Store.self) private var store
    var body: some View {
        Form {
            LabeledContent("Project", value: store.projectId.isEmpty ? "Not configured" : store.projectId)
            if let account = store.account {
                LabeledContent("Signed in as", value: account.email ?? "Google account")
                LabeledContent("UID") { Text(account.uid).monospaced().textSelection(.enabled) }
                Button("Sign out", role: .destructive) { Task { await store.signOut() } }
            } else {
                LabeledContent("Account", value: "Not signed in")
            }
            Text("FitMesh signs in with Google and reads data through your Firestore security rules. Read-only.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420)
    }
}
