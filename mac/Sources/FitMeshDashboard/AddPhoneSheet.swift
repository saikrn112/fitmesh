import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Self-serve guide for adding a family member's Android phone. The participant APK is bundled in
/// FitMesh.app (Resources/FitMesh.apk), so this works on any Mac without developer tools.
struct AddPhoneSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var saved: URL?

    private var bundledAPK: URL? { Bundle.main.url(forResource: "FitMesh", withExtension: "apk") }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                if let icon = NSApp.applicationIconImage { Image(nsImage: icon).resizable().frame(width: 48, height: 48) }
                VStack(alignment: .leading) {
                    Text("Add a phone").font(.title2.bold())
                    Text("Android 9 or newer. About 5 minutes, with the phone in hand.").foregroundStyle(.secondary)
                }
            }

            step(1, "Send them the FitMesh app") {
                HStack {
                    Button("Save Android app…", action: saveAPK).disabled(bundledAPK == nil)
                    if let saved {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    }
                }
                Text(bundledAPK == nil
                     ? "This build doesn't include the Android app. Rebuild with mac/scripts/build_app.sh."
                     : "Share the saved FitMesh.apk by Google Drive, WhatsApp or email.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            step(2, "Install it on their phone") {
                Text("Open the file → if asked, allow installing from that app → **Install**. If Play Protect warns, tap **More details → Install anyway** (it's your family's private app).")
            }
            step(3, "They open FitMesh and tap **Agree and start**") {
                Text("Older phones (Android 9–13) need **Health Connect** from the Play Store first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            step(4, "Approve it here") {
                Text("It appears under **Waiting for approval** (you'll get a notification). Click **Approve…**, check the Phone ID matches their screen, give it a name.")
            }
            step(5, "They tap **Allow health access** and turn on every switch") {
                Text("It syncs on its own from then on. Also set FitMesh **and their watch app** to unrestricted battery: Settings → Apps → FitMesh → Battery → Unrestricted.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24)
        .frame(width: 520)
    }

    @ViewBuilder
    private func step<Content: View>(_ n: Int, _ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 26, height: 26)
                .background(Palette.sleepLight.opacity(0.18), in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content().font(.callout)
            }
        }
    }

    private func saveAPK() {
        guard let apk = bundledAPK else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FitMesh.apk"
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: apk, to: dest); saved = dest } catch { saved = nil }
    }
}
