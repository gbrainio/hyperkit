import Foundation
import SafariServices
import SwiftUI

/// App-level configuration — the programmatic layer every declaration
/// resolves through (design doc, "the layering law"). Declarations never
/// implement behavior; they produce inputs to `ShellStackModel.decide`.
public struct ShellConfiguration {
    /// Where links that leave the app's origin go. The per-link
    /// `data-shell="external"` declaration forces external handling; THIS
    /// value decides what "external" means.
    public enum ExternalLinks {
        /// SFSafariViewController presented over the app (default: the user
        /// stays in context, Safari's cookie jar, Reader, share sheet).
        case inAppBrowser
        /// Hand off to the system browser app.
        case systemBrowser
    }

    public var externalLinks: ExternalLinks = .inAppBrowser

    /// The decision an interceptor can return for a URL about to load.
    public enum Decision {
        /// Load in the web view as usual.
        case allow
        /// Treat as external (resolved per `externalLinks`).
        case external
        /// Drop the navigation entirely. The resolver's default for
        /// non-http(s) schemes (S2) — an interceptor that WANTS tel:/mailto:
        /// claims them explicitly, so the escape hatch survives.
        case deny
        /// The interceptor's caller runs this instead of any navigation —
        /// e.g. hand the URL to ASWebAuthenticationSession. The closure is
        /// the ONLY place custom behavior lives, and it was registered
        /// programmatically, so the law holds.
        case handle(() -> Void)
    }

    /// How `.external` under `.systemBrowser` actually opens — injected so
    /// the package model never touches UIApplication directly (testability +
    /// the macOS build). Default set by the app (UIApplication.shared.open).
    public var openExternally: (URL) -> Void = { _ in }

    /// How a same-origin link asked for in a new window (Command-click, a
    /// middle click) opens one: the app makes a window with its own
    /// `ShellStackModel` at that URL. Nil, the default, opens no window:
    /// the link opens as it would with no modifier.
    public var openWindow: ((URL) -> Void)?

    /// Ordered interceptor chain — the app's programmatic override point
    /// (auth flows, deep-link rewriting). First non-nil answer wins;
    /// all-nil falls through to same-origin/cross-origin defaults.
    public var interceptors: [(URL) -> Decision?] = []

    /// Runs before the root loads a sheet flow's landing (design doc §3):
    /// what a sheet's web view set in the shared cookie store has to be
    /// visible to the root's web view first, or the root asks for the
    /// landing signed out. The default pushes every cookie in the store
    /// back through it, which is what makes WebKit hand them to every web
    /// view on the store; tests swap in a closure that records the order.
    public var settleCookies: @MainActor () async -> Void = { await ShellCookies.settle() }

    /// The declarative keys themselves are configuration: each named value
    /// the bridge reports is produced by a CSS query against the page, and
    /// the built-in conventions (shell:title, theme-color, shell:present)
    /// are just the preregistered defaults. Apps re-point or extend —
    /// `queries["hero"] = ShellQuery(...meta[property="og:image"]...)` —
    /// and the value arrives in every state snapshot under that key.
    public var queries: [String: ShellQuery] = ShellQuery.defaults

    /// The one face the shell is set in, everywhere it draws a word: the
    /// nav bar's title and line and its back button, worded items (Done),
    /// the glass bar's labels, the offline card. Nil is the system face.
    /// The app registers the face from its own bundle and names the
    /// family here (the site's own, say), so the chrome and the page under it read in
    /// one voice and never two.
    /// Weights come off the face itself, so a variable font carries the
    /// whole ladder in one file. The stack sets it once, at its root, as
    /// the environment every shell view reads (`\.shellConfiguration`,
    /// and `\.font` for any text that names no style of its own).
    public var fontFamily: String?

    /// This app's build number, said on every request (`<userAgentProduct>/<build>`
    /// in the user agent) so the server can answer with the oldest build it
    /// still serves (`X-Shell-Minimum-Build`, design doc "Compatibility").
    /// Below that line a screen shows the update card instead of a page it
    /// cannot work. Zero is a build that says nothing (a local Debug run).
    public var build: Int = 0

    /// How the app answers an HTTP authentication challenge (Basic or
    /// Digest, a staging site behind a password) from its own origin: with
    /// a credential it keeps (`URLCredentialStorage`) or one it asked the
    /// person for. Nil, the default, is WebKit's default handling, as
    /// before. Challenges from any other host never reach it.
    public var authenticate: (@MainActor (URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?))?

    /// Whether to trust the certificate the app's own origin presents over
    /// https, for a server that is known by its key rather than by a
    /// certificate authority (a self-hosted server with a self-signed
    /// certificate, recognised by a pin the person was given). Asked with
    /// the server's `SecTrust` and the origin, for every TLS connection a
    /// screen's web view makes to that scheme, host and port (pages,
    /// fetches, WebSockets, downloads). True trusts it, false refuses the
    /// connection, nil is the system's own evaluation. Nil, the default
    /// hook, is the system's evaluation everywhere, as before. Any other
    /// host is never asked about: its certificate is the system's to judge.
    public var trustServer: (@MainActor (SecTrust, URL) -> Bool?)?

    /// Whether the keyboard keeps WebKit's bar of previous, next and done
    /// over it when a field in a page is being typed in (iPhone and iPad).
    /// It is a browser's furniture: an app whose pages are conversations or
    /// single fields turns it off, and the keyboard then sits directly under
    /// the page. True, the default, is WebKit as it comes.
    public var formAccessoryBar: Bool = true

    /// On an iPad's wide window, let the page be its own chrome: no bar of
    /// the shell's over a root screen, and the page runs to the top of the
    /// window, so a sidebar it draws is full height, as the system's are.
    /// The page pads itself by `env(safe-area-inset-top)` and keeps its
    /// own header and buttons, as it does in a browser at that width
    /// (`shell-toolbar` is not set there). A pushed screen and a sheet
    /// keep the shell's bar; a phone-shaped window and a Mac, whose window
    /// needs its toolbar, are as before. A root whose page is split into
    /// the platform's columns (`data-shell-pane`) keeps the shell's bar too:
    /// the columns' show and hide are the platform's buttons, in its bar,
    /// and the page is told (`shell-toolbar`). False, the default, draws
    /// the shell's toolbar on every wide window.
    public var widePageChrome: Bool = false

    /// On a Mac, let the page run under the window's toolbar to the top of
    /// the window, so a sidebar it draws is full height, as the system's
    /// are. The toolbar is still there, with no background of its own: the
    /// window's buttons, the page's folds, title and items stand over the
    /// page, and the window drags by it. The page keeps what it draws
    /// clear of the bar with `var(--shell-inset-top, 0px)`, the bar's
    /// height, and paints whatever should stand behind it. The window has
    /// no line under its title bar, and the title starts just past the
    /// page's sidebar (`data-shell-sidebar`), following it as it folds.
    /// A sheet is as before. False, the default, ends the page under an
    /// opaque toolbar.
    public var pageUnderBar: Bool = false

    /// Where the update card sends a person: TestFlight for a staging app,
    /// the store for the shipped one. Nil shows the card with no button.
    public var updateURL: URL?

    /// The product token the shell's web views add to the user agent,
    /// ahead of the build: the one thing a server reads to know a request
    /// comes from the app and not a browser. An app names its own
    /// (`MyAppShell`), and its server looks for that.
    /// Whether a page may turn on a screen's performance probe with
    /// `<meta name="shell:probe" content="/path">` (protocol: "How a screen
    /// performs"). On in a Debug build, off in a release one (TestFlight,
    /// the App Store): a probe is for whoever is working on the pages.
    /// Set it to turn one on in a release build too.
    public var probes: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    public var userAgentProduct: String = "Hyperkit"


    /// The user agent's suffix: the product token and the build.
    public var userAgentSuffix: String { "\(userAgentProduct)/\(build)" }

    /// Whether a build is below the line the server drew. A server that
    /// draws none (no header, an older server) serves everyone.
    public static func outdated(build: Int, minimum: Int?) -> Bool {
        guard let minimum, minimum > 0 else { return false }
        return build < minimum
    }

    /// The face at a text style and weight: the family at the style's
    /// size, scaling with it, or the system's own style when no family
    /// is named.
    public func font(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        font(size: Self.size(of: style), weight: weight, relativeTo: style)
    }

    /// The face at an exact size, scaling with `style`.
    public func font(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) -> Font {
        if let family = fontFamily {
            return Font.custom(family, size: size, relativeTo: style).weight(weight)
        }
        return Font.system(style).weight(weight)
    }

    /// The default point size of each text style, so a custom face sits
    /// where the system's would (the Dynamic Type table at the large
    /// setting).
    static func size(of style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }

    public init() {}
}

/// The configuration as every shell view reads it, set once by the stack
/// at its root. A view that draws a word takes its font from here, so
/// the family is one setting and not one per view.
private struct ShellConfigurationKey: EnvironmentKey {
    static let defaultValue = ShellConfiguration()
}

private struct ShellContainerSizeKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 390, height: 844)
}

extension EnvironmentValues {
    /// The stack's own size, for chrome that sizes itself to the window
    /// (a popover under the title, the title's width).
    public var shellContainerSize: CGSize {
        get { self[ShellContainerSizeKey.self] }
        set { self[ShellContainerSizeKey.self] = newValue }
    }

    public var shellConfiguration: ShellConfiguration {
        get { self[ShellConfigurationKey.self] }
        set { self[ShellConfigurationKey.self] = newValue }
    }
}

/// One named page query: candidates tried in order, first match wins.
/// `attribute` nil reads textContent.
public struct ShellQuery: Codable, Equatable {
    public struct Candidate: Codable, Equatable {
        public var selector: String
        public var attribute: String?
        /// Read a COMPUTED style property off the matched element instead of
        /// an attribute — how theme color derives from the page's actual
        /// rendered background when no meta declares one (Safari's default).
        public var computedStyle: String?
        /// "color" values are normalized to sRGB in the bridge via canvas —
        /// modern WebKit serializes computed colors in their authored space
        /// (oklch stayed oklch and parsed to nothing; caught on camera), and
        /// canvas is the universal any-CSS-color → rgb converter.
        public var kind: String?
        public init(
            _ selector: String, attribute: String? = nil,
            computedStyle: String? = nil, kind: String? = nil
        ) {
            self.selector = selector
            self.attribute = attribute
            self.computedStyle = computedStyle
            self.kind = kind
        }
    }

    public var candidates: [Candidate]
    public init(_ candidates: [Candidate]) { self.candidates = candidates }

    public static let defaults: [String: ShellQuery] = [
        "title": ShellQuery([
            .init(#"meta[name="shell:title"]"#, attribute: "content"),
            .init("title"),
        ]),
        // The RENDERED background wins — it cannot disagree with the page.
        // A theme-color meta is a hand-mirrored hex that drifts from the
        // CSS it imitates (a themed ground narrowed its tokens; the
        // declared value striped EVERY themed screen — caught on a phone,
        // regressed exactly when a rebase re-added the metas and put them
        // first). The meta stays as the LAST resort for pages whose
        // backgrounds are transparent; Safari still reads it natively.
        "themeColor": ShellQuery([
            .init("body", computedStyle: "background-color", kind: "color"),
            .init("html", computedStyle: "background-color", kind: "color"),
            .init(#"meta[name="theme-color"]"#, attribute: "content", kind: "color"),
        ]),
        // A page's own markup first: a live navigation replaces the
        // body but never <head>, so a meta there speaks only for the
        // document as served (the bridge drops it on a live redirect).
        // The page's accent (CSS accent-color on the root element), the
        // web's own word for the colour of its controls: the native
        // chrome's tint. `auto` is no colour and reads as nothing.
        "accentColor": ShellQuery([
            .init("html", computedStyle: "accent-color", kind: "color"),
        ]),
        // Whose pages these are: an account switch parks one account's
        // tabs and brings back the other's.
        "account": ShellQuery([
            .init(#"meta[name="shell:account"]"#, attribute: "content"),
        ]),
        "present": ShellQuery([
            .init("[data-shell-present]", attribute: "data-shell-present"),
            .init(#"meta[name="shell:present"]"#, attribute: "content"),
        ]),
        // How tall a sheet showing the page stands: `fit` is as tall as
        // the page. Read as `present` is, the page's own markup first.
        "sheet": ShellQuery([
            .init("[data-shell-sheet]", attribute: "data-shell-sheet"),
            .init(#"meta[name="shell:sheet"]"#, attribute: "content"),
        ]),
        // Where the screen's performance reports go (`ShellProbe`).
        "probe": ShellQuery([
            .init(#"meta[name="shell:probe"]"#, attribute: "content"),
        ]),
    ]
}
