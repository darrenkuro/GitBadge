import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// Host App
// ─────────────────────────────────────────────────────────────────────────────
//
// Applies the config file for the extension at each launch and shows the result,
// with how to enable the extension. From a terminal it prints the result instead.
// ─────────────────────────────────────────────────────────────────────────────

@main
struct GitBadgeApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        if isatty(STDOUT_FILENO) != 0 {
            let result = applyConfig()
            print(result.report)
            exit(result.ok ? 0 : 1)
        }
    }

    var body: some Scene {
        Window("GitBadge", id: "main") {
            ContentView(status: delegate.status)
        }
        .windowResizability(.contentSize)
    }
}

// Applies the config at launch and each time the app is opened again.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let status = Status()

    func applicationDidFinishLaunching(_ notification: Notification) {
        status.apply()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        status.apply()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@Observable
final class Status {
    var report = "Applying \(configPath)…"

    // The folder scan can take seconds, so it runs off the main thread.
    func apply() {
        DispatchQueue.global(qos: .userInitiated).async {
            let report = applyConfig().report
            DispatchQueue.main.async { self.report = report }
        }
    }
}

struct ContentView: View {
    let status: Status

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                Text(status.report)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            Text("After editing the config, apply it with: open -g -a GitBadge")
                .font(.callout)
                .foregroundStyle(.secondary)

            Text("Enable the extension in System Settings → General → Login Items & Extensions → Extensions → GitBadge ⓘ → File Provider")
                .font(.callout)
                .foregroundStyle(.secondary)

            Button("Open Login Items & Extensions") {
                // Deep link; opens General → Login Items & Extensions in System Settings
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences")!
                )
            }
        }
        .padding(20)
        .frame(width: 560, height: 380)
    }
}
