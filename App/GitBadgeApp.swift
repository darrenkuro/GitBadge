import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// Host App
// ─────────────────────────────────────────────────────────────────────────────
//
// FinderSync extensions MUST live inside a host app. This is that host app.
// It exists primarily as a container — the real work happens in the extension.
//
// The app just shows instructions for enabling the extension, since macOS
// requires the user to manually enable Finder extensions in System Settings.
// ─────────────────────────────────────────────────────────────────────────────

@main
struct GitBadgeApp: App {
    var body: some Scene {
        Window("GitBadge", id: "main") {
            ContentView()
                .frame(width: 400, height: 200)
        }
        .windowResizability(.contentSize)
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)

            Text("GitBadge Extension Installed")
                .font(.title2)
                .fontWeight(.semibold)

            Text("Enable the extension in:")
                .foregroundStyle(.secondary)

            Text("System Settings → General → Login Items & Extensions → Extensions → GitBadge ⓘ → File Provider")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Button("Open Login Items & Extensions") {
                // Deep link; opens General → Login Items & Extensions in System Settings
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences")!
                )
            }
        }
        .padding(32)
    }
}
