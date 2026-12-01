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
                Button("Refresh") { Task { await store.refresh() } }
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
        @Bindable var store = store
        Form {
            TextField("Firebase project ID", text: $store.projectId)
            TextField("gcloud path", text: Binding(
                get: { UserDefaults.standard.string(forKey: "gcloudPath") ?? "" },
                set: { UserDefaults.standard.set($0, forKey: "gcloudPath") }),
                prompt: Text(FirestoreClient.gcloudPath() ?? "auto-detect"))
            Text("Data is read with your `gcloud` login (gcloud auth login). Read-only.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420)
    }
}
