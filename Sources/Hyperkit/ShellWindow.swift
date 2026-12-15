import Foundation

/// What a window of the app is for. The rules a window lives by are its
/// kind's, decided when it is made and never worked out afterwards from
/// what its page happens to say.
public enum ShellWindowKind: String, Codable, Hashable, Sendable {
    /// The app: tabs, the sidebar its pages declare, the place a launch
    /// comes back to. What a launch, Command-N and a Command-click open.
    case main
    /// One page that stands by itself (a link that said
    /// `data-shell="window"`): a sheet that is a window. It never has a
    /// sidebar or tabs and nothing about it is remembered for a launch.
    /// `dismiss` closes it. Once one of its pages has declared the flow
    /// (`sheet`, as the same page declares where it opens as a sheet), a
    /// page that does not is the landing: the window closes and the window
    /// that opened it shows the landing, as the screen under a sheet does.
    case page
}

/// A window the app is asked to open: which page, what kind of window, and
/// the window that asked. This is all that crosses to the app
/// (`ShellConfiguration.openWindow`), and the app hands it back whole to the
/// new window's model (`ShellStackModel.open(_:)`), so nothing about the
/// window is guessed on either side. It is a value the system can keep
/// (`WindowGroup(for: ShellWindowRequest.self)`), so a window restored at
/// launch is still the kind it was.
public struct ShellWindowRequest: Codable, Hashable, Sendable {
    public var url: URL
    public var kind: ShellWindowKind
    /// The model that asked (`ShellStackModel.id`): where a page window's
    /// flow lands. Nil for a window nobody's page asked for.
    public var opener: UUID?

    public init(url: URL, kind: ShellWindowKind = .main, opener: UUID? = nil) {
        self.url = url
        self.kind = kind
        self.opener = opener
    }

    // One window for a page, whoever asked: the same page asked for again
    // is the window already open (SwiftUI brings an equal value's forward).
    public static func == (a: Self, b: Self) -> Bool { a.url == b.url && a.kind == b.kind }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(kind)
    }
}
