import Hyperkit
import SwiftUI

/// The harness's app: the fixture server, and a Hyperkit stack pointed at
/// it. Nothing in here routes: every screen is what a fixture page says.
@main
struct HarnessApp: App {
    var body: some Scene {
        WindowGroup {
            HarnessRoot()
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 760)
        #endif
    }
}

struct HarnessRoot: View {
    @State private var model: ShellStackModel?
    @State private var failure: String?

    var body: some View {
        Group {
            if let model {
                ShellStack(model: model)
            } else if let failure {
                Text(failure)
            } else {
                ProgressView()
            }
        }
        .task {
            guard model == nil else { return }
            do {
                let fixtures = Bundle.main.resourceURL!.appendingPathComponent("Fixtures")
                let server = try FixtureServer(root: fixtures)
                let origin = try await server.start()
                Self.server = server
                var configuration = ShellConfiguration()
                configuration.userAgentProduct = "HarnessShell"
                #if os(iOS)
                configuration.openExternally = { UIApplication.shared.open($0) }
                #else
                configuration.openExternally = { NSWorkspace.shared.open($0) }
                #endif
                // Each run starts at the origin: no place is kept between runs.
                let defaults = UserDefaults(suiteName: "harness-\(UUID().uuidString)")!
                let made = ShellStackModel(origin: origin, configuration: configuration)
                made.defaults = defaults
                made.start()
                model = made
            } catch {
                failure = "The fixture server did not start: \(error)"
            }
        }
    }

    /// Kept for the life of the app.
    @MainActor static var server: FixtureServer?
}
