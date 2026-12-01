// swift-tools-version: 5.9
// FitMesh operator dashboard: a native macOS app (SwiftUI + Swift Charts).
// Build the .app with mac/scripts/build_app.sh.
import PackageDescription

let package = Package(
    name: "FitMeshDashboard",
    platforms: [.macOS("14.0")],
    targets: [
        .executableTarget(name: "FitMeshDashboard", path: "Sources/FitMeshDashboard"),
    ]
)
