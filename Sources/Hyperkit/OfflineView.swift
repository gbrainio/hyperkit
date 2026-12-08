import SwiftUI

/// What a screen shows when its ORIGIN has nothing to give it (design doc
/// §8): the container owns connectivity, so this is native — a webview
/// with an unreachable origin renders void, and a captive portal renders
/// someone else's page. One calm card, one honest line per failure
/// shape, one Retry. The stack ALSO retries by itself when the network
/// path comes back (ShellStackModel's path monitor), so Retry is the
/// impatient path, not the only one.
struct OfflineView: View {
    @ObservedObject var screen: ShellScreen
    /// DEBUG builds show which origin failed (LAN dev loops point
    /// devices at private IPs that vanish when you leave the building).
    var originHint: String?
    /// The shell's one face, from the environment the stack sets at its
    /// root: this card is the only native screen a person reads, and it
    /// reads like the app, not like the system.
    @Environment(\.shellConfiguration) private var type

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(headline)
                .font(type.font(.title3, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(body_)
                .font(type.font(.callout))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if screen.loadFailure == .outdated {
                // The one way out of an old build is a new one: the
                // button opens where this app updates from (TestFlight
                // for staging, the store for the shipped app).
                if let update = type.updateURL {
                    Button(action: { type.openExternally(update) }) {
                        Text("Update \(appName)")
                            .font(type.font(.body, weight: .semibold))
                            .padding(.horizontal, 28)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
                } else {
                    // Nowhere to update from: the same page in the
                    // system's browser, which the server still serves, so
                    // the card is never a full stop.
                    Button(action: { screen.openInBrowser() }) {
                        Text("Open in Browser")
                            .font(type.font(.body, weight: .semibold))
                            .padding(.horizontal, 28)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
                }
            } else {
                Button(action: { screen.retry() }) {
                    Text("Try again")
                        .font(type.font(.body, weight: .semibold))
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 8)
            }
            if let originHint {
                Text(originHint)
                    .font(type.font(.footnote))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 16)
            }
        }
        .padding(32)
        .frame(maxWidth: 420)
    }

    private var icon: String {
        switch screen.loadFailure {
        case .hijacked: "wifi.exclamationmark"
        case .outdated: "arrow.down.circle"
        default: "antenna.radiowaves.left.and.right.slash"
        }
    }

    /// The app's own name, from its bundle: Hyperkit is generic, and a
    /// product is named the way its own bundle names it.
    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "the server"
    }

    private var headline: String {
        switch screen.loadFailure {
        case .hijacked: "This network wants a sign-in first"
        case .timedOut: "Taking too long to reach \(appName)"
        case .outdated: "This version of \(appName) needs an update"
        default: "Can't reach \(appName) right now"
        }
    }

    private var body_: String {
        switch screen.loadFailure {
        case .hijacked:
            "Open Safari and sign in to this network, then come back and try again."
        case .outdated:
            "\(appName) has moved on since this build. Update it and everything carries on where you left it."
        case .timedOut:
            "Your connection looks shaky. Hang on, or try again now."
        default:
            "Check that you're online, then try again. We'll also retry by ourselves the moment your connection returns."
        }
    }
}
