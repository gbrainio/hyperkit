import Foundation
import WebKit

/// Something the app adds to HTML: an object on `window` a page can use
/// (`window.shellDictation`), what the app does when the page asks, and the
/// window events it answers with (`shell:dictation`). Speech to text is the
/// first (docs/extensions.md); each is one of these, and the screens and the
/// stack know them only through it.
///
/// An extension is on where the app can offer it: `available(in:)` reads
/// what the app already declares (an Info.plist key, an entitlement), never
/// a setting. A page finds out by looking for its object, as it would for a
/// browser feature.
///
/// One instance lives with each screen and speaks for that screen's page.
/// What belongs to the whole app (there is one microphone) is the
/// extension's own to keep, in a static.
@MainActor
public protocol ShellExtension: AnyObject {
    /// Its name on the wire: the `kind` of the page's bridge messages, and
    /// the `shell:<kind>` event it answers with. Forever, once shipped.
    static var kind: String { get }

    /// Whether this app can offer it, from what the app declares.
    nonisolated static func available(in bundle: Bundle) -> Bool

    /// The page's half, run at the document's start so the page's own
    /// scripts find it already there. Posts `{kind, ...}` to the shell's
    /// message handler.
    static var script: String { get }

    init(page: WKWebView)

    /// One message from the page (`kind` is this extension's).
    func receive(_ message: [String: Any])

    /// The page's screen came into view (a pushed screen popped back to, a
    /// root switched to): it may want to take up something that went on
    /// while it was away.
    func shown()
}

public extension ShellExtension {
    func shown() {}
}

/// The extensions Hyperkit carries. Each one on where the app can offer it.
@MainActor
public enum ShellExtensions {
    public static let builtIn: [any ShellExtension.Type] = [ShellDictation.self, ShellPurchases.self]

    /// The built-in extensions this app can offer.
    public static func available(in bundle: Bundle = .main) -> [any ShellExtension.Type] {
        builtIn.filter { $0.available(in: bundle) }
    }
}
