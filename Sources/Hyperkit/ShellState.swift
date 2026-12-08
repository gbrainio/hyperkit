import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One `state` snapshot from the bridge — the whole content-side story of a
/// screen at a moment in time (interfaces doc §5). Native diffs successive
/// snapshots; the bridge stays nearly stateless.
public struct ShellState: Codable, Equatable {
    public var url: String
    /// Every configured query's result, keyed by query name
    /// (ShellConfiguration.queries). The built-in accessors below read the
    /// default keys; app-registered keys are read here directly.
    public var values: [String: String?]
    public var tabs: [ShellTab]
    /// The screen hides the glass bar while it is on top
    /// (`<nav data-shell-tabs="hidden">`, UIKit's hidesBottomBarWhenPushed):
    /// a chat, whose composer is the bottom of a phone. Its tabs still
    /// count, for a wide window's toolbar and for the lanes.
    public var tabsHidden: Bool
    /// The page's header, read off its own `[data-shell-chrome="header"]`
    /// (design doc §5, "the header is read two ways"): native draws the nav
    /// bar from it and the web one hides. Nil when the document has no
    /// such header (a marketing page, the sign-in sheet).
    public var header: ShellHeader?
    /// The title's menu (`<nav data-shell-menu>`), in its groups: empty
    /// when the page has none.
    public var menu: [ShellMenuGroup]
    /// Destinations the page asks to keep ready (`data-shell-warm` on a
    /// `popover` or `sheet` link), as absolute URLs.
    public var warm: [ShellWarmLink]
    /// The page's `<meta name="theme-color">` tags, each with its media.
    public var themeColors: [ShellThemeColor]
    /// The sidebar's fold, wherever the page put it.
    public var sidebarFold: ShellHeaderItem? { header?.sidebar ?? folds.first(where: { $0.id == "sidebar" }) }
    /// The trailing column's fold, wherever the page put it.
    public var inspectorFold: ShellHeaderItem? { header?.inspector ?? folds.first(where: { $0.id == "inspector" }) }

    /// The page's content height (its body's, with its margins), in CSS
    /// pixels: a popover under the title and a sheet that fits are sized
    /// to it.
    public var height: Double?
    /// The page's folds (`data-shell-item="sidebar"` and `"inspector"`),
    /// read from anywhere in the page, header or not: a wide window draws
    /// them at its toolbar's edges. A header carries them among its items
    /// too, as it always has.
    public var folds: [ShellHeaderItem]

    /// From the "title" query: `meta[name="shell:title"]`, else `<title>`.
    public var title: String? { values["title"] ?? nil }
    /// From the "themeColor" query — native paints its container with it,
    /// the way Safari tints chrome from the same meta (interfaces §5).
    public var themeColor: String? { values["themeColor"] ?? nil }
    /// From the "accentColor" query: the root element's computed CSS
    /// `accent-color`, when it is a colour.
    public var accentColor: String? { values["accentColor"] ?? nil }
    /// From the "present" query: `meta[name="shell:present"]`.
    public var present: String? { values["present"] ?? nil }
    /// From the "sheet" query: `data-shell-sheet`, else
    /// `meta[name="shell:sheet"]`. `fit` asks a sheet showing the page to
    /// be as tall as the page (`SheetFit`).
    public var sheet: String? { values["sheet"] ?? nil }
    /// From the "probe" query: `meta[name="shell:probe"]`, the path a
    /// screen's performance reports go to.
    public var probe: String? { values["probe"] ?? nil }

    public init(
        url: String, values: [String: String?] = [:], tabs: [ShellTab] = [], header: ShellHeader? = nil,
        menu: [ShellMenuGroup] = [], warm: [ShellWarmLink] = [], tabsHidden: Bool = false
    ) {
        self.tabsHidden = tabsHidden
        self.warm = warm
        self.themeColors = []
        self.folds = []
        self.url = url
        self.values = values
        self.tabs = tabs
        self.header = header
        self.menu = menu
    }

    // Keys a snapshot may lack (an older bridge, a test fixture) decode to
    // nothing rather than failing (design doc §9).
    enum CodingKeys: String, CodingKey { case url, values, tabs, tabsHidden, header, menu, warm, height, themeColors, folds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        values = try c.decodeIfPresent([String: String?].self, forKey: .values) ?? [:]
        tabs = try c.decodeIfPresent([ShellTab].self, forKey: .tabs) ?? []
        tabsHidden = (try? c.decodeIfPresent(Bool.self, forKey: .tabsHidden)) ?? false
        header = try c.decodeIfPresent(ShellHeader.self, forKey: .header)
        menu = (try? c.decodeIfPresent([ShellMenuGroup].self, forKey: .menu)) ?? []
        height = try? c.decodeIfPresent(Double.self, forKey: .height)
        themeColors = (try? c.decodeIfPresent([ShellThemeColor].self, forKey: .themeColors)) ?? []
        folds = (try? c.decodeIfPresent([ShellHeaderItem].self, forKey: .folds)) ?? []
        // An entry with a presentation this build does not know is dropped.
        warm = ((try? c.decodeIfPresent([ShellWarmLink].self, forKey: .warm)) ?? []).filter {
            $0.presentation == .popover || $0.presentation == .sheet
        }
    }
}

/// A screen's header as the page declares it: the name in the middle, a
/// line under it, and the controls either side as ITEMS native draws in
/// the nav bar. An item is an anchor in the page; native never routes, a
/// tap clicks the anchor (`ShellScreen.activate(item:)`), so the server
/// keeps deciding where ‹, ≡ and the rest go. `back` is the item with id
/// "back": on a pushed screen native's own back button stands in for it.
public struct ShellHeader: Codable, Equatable {
    public var title: String?
    public var subtitle: String?
    public var items: [ShellHeaderItem]
    /// The title's own link (`data-shell-title` on an `<a href>`, or on an
    /// element holding one): the bar's title is a button that clicks it.
    public var titleHref: String?
    /// How the title's link opens (its `data-shell`): a title that opens
    /// something over the page (a sheet, a popover) wears a chevron.
    public var titlePresent: String?

    public init(title: String? = nil, subtitle: String? = nil, items: [ShellHeaderItem] = [], titleHref: String? = nil, titlePresent: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.items = items
        self.titleHref = titleHref
        self.titlePresent = titlePresent
    }

    /// Whether the title opens something over the page rather than
    /// going somewhere.
    public var titleOpens: Bool {
        titleHref != nil && (titlePresent == ShellPresentation.sheet.rawValue || titlePresent == ShellPresentation.popover.rawValue)
    }

    public var back: ShellHeaderItem? { items.first(where: { $0.id == "back" }) }
    /// Everything but the way back, in the page's order: the screen's
    /// action, the menu, you.
    public var trailing: [ShellHeaderItem] { items.filter { $0.id != "back" && $0.id != "sidebar" && $0.id != "inspector" } }
    /// Whether a sheet's ✕ stands at the leading edge. Alone it stands at
    /// the trailing one; beside the page's own action (Share, Save) it
    /// moves across, as a sheet's Cancel does, so a tap meant for one is
    /// never the other.
    public var closeLeads: Bool { !trailing.isEmpty }
    /// The page's own close (`data-shell-item="close"`, or an item drawn
    /// as one): a sheet that declares it wears it in place of the app's.
    public var close: ShellHeaderItem? { trailing.first(where: { $0.id == "close" || $0.icon == "close" }) }
    /// What a Mac sheet's bar draws beside its title: the page's items, as
    /// a phone's sheet bar draws them, less its close (the bar's way out)
    /// and you (a window's, not a sheet's).
    public var sheetItems: [ShellHeaderItem] {
        let close = close
        return trailing.filter { $0 != close && $0.id != "account" && $0.wideOnly != true }
    }
    /// The sidebar's show/hide, which a wide layout draws at the leading edge.
    public var sidebar: ShellHeaderItem? { items.first(where: { $0.id == "sidebar" }) }
    /// The trailing column's show/hide, which a wide layout draws at the trailing edge.
    public var inspector: ShellHeaderItem? { items.first(where: { $0.id == "inspector" }) }
}

public struct ShellHeaderItem: Codable, Equatable, Identifiable {
    public var id: String
    /// Its accessible name; drawn as text when there is no icon.
    public var label: String
    /// A semantic icon (design doc §2), mapped per platform by ShellIconMap.
    public var icon: String?
    public var href: String?
    /// The item stands in a wide window's toolbar too (`data-shell-toolbar`),
    /// where the page's other items are left to the page.
    public var toolbar: Bool?
    /// The item stands in a wide window's toolbar and nowhere else
    /// (`data-shell-toolbar="only"`): a phone's bar leaves it out.
    public var wideOnly: Bool?
    /// How much the item matters when the bar has no room for all of them
    /// (`data-shell-priority`, an integer; higher stays). Nil is 0. The
    /// bar drops the lowest rather than let the system bury items in an
    /// overflow menu (`ShellChrome`, the toolbar's budget).
    public var priority: Int?

    public init(id: String, label: String, icon: String? = nil, href: String? = nil, toolbar: Bool? = nil, wideOnly: Bool? = nil, priority: Int? = nil) {
        self.id = id
        self.label = label
        self.icon = icon
        self.href = href
        self.toolbar = toolbar
        self.wideOnly = wideOnly
        self.priority = priority
    }

    enum CodingKeys: String, CodingKey { case id, label, icon, href, toolbar, wideOnly, priority }

    // An item's optional keys may be missing or the wrong shape (an older
    // bridge, a page's odd value): each decodes to nothing on its own.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        href = try? c.decodeIfPresent(String.self, forKey: .href)
        toolbar = try? c.decodeIfPresent(Bool.self, forKey: .toolbar)
        wideOnly = try? c.decodeIfPresent(Bool.self, forKey: .wideOnly)
        priority = try? c.decodeIfPresent(Int.self, forKey: .priority)
    }
}

/// One `<meta name="theme-color">`: its colour, normalised by the bridge,
/// and its `media`, if any.
public struct ShellThemeColor: Codable, Equatable {
    public var media: String?
    public var color: String

    public init(media: String? = nil, color: String) {
        self.media = media
        self.color = color
    }
}

/// A destination kept ready: the link's absolute URL and how it opens.
public struct ShellWarmLink: Codable, Equatable {
    public var href: String
    public var present: String
    public var presentation: ShellPresentation? { ShellPresentation(rawValue: present) }
    public var url: URL? { URL(string: href) }

    public init(href: String, present: String) {
        self.href = href
        self.present = present
    }
}

/// One group of the title's menu: a `[role="group"]` in the nav and its
/// `aria-label`, or the nav's ungrouped links, with no label.
public struct ShellMenuGroup: Codable, Equatable {
    public var label: String?
    public var items: [ShellMenuItem]

    public init(label: String? = nil, items: [ShellMenuItem]) {
        self.label = label
        self.items = items
    }
}

/// One link in the title's menu: its words, a second line
/// (`data-shell-subtitle` inside the link), an icon, and whether it is the
/// page in view (`aria-current`). A choice clicks the page's own link.
public struct ShellMenuItem: Codable, Equatable {
    public var label: String
    public var detail: String?
    public var icon: String?
    public var href: String
    public var current: Bool

    public init(label: String, detail: String? = nil, icon: String? = nil, href: String, current: Bool = false) {
        self.label = label
        self.detail = detail
        self.icon = icon
        self.href = href
        self.current = current
    }
}

public struct ShellTab: Codable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var icon: String?
    public var href: String?
    public var active: Bool
    /// The page the tab opens in the app when its own page is the
    /// switcher beside it (`data-shell-root`): Workspaces opens a
    /// workspace, and the list is the screen to its left; Account opens
    /// the person's page, and the switcher is to its left. Absent, the tab's href is its root and it has no
    /// drawer.
    public var root: String?
    /// The tab's visible word apart from its name (`data-shell-label`):
    /// Account's is the email, for a wide window's toolbar, which draws
    /// you at its edge on every page (the phone header's account item
    /// carries it too, but a chat page has no such item).
    public var detail: String?
    /// The section the tab is in, plural, as the web's masthead words it
    /// (`data-shell-section`: Workspaces, Tools, Accounts), where `label`
    /// is the place the phone's bar names, singular (`data-shell-place`:
    /// Workspace, Tools, Account). A wide window's toolbar switch says the
    /// section; a phone's drawer button is named for it.
    public var section: String?
    /// The drawer button's picture (`data-shell-section-icon`): the thing
    /// you switch among, the squares for workspaces, people for accounts,
    /// never a sidebar glyph.
    public var sectionIcon: String?
    /// The tab is you, not a section (`data-shell-account`): a wide
    /// window draws it apart, at the toolbar's trailing edge.
    public var account: Bool?

    /// You: declared, or the legacy id `account`.
    public var isAccount: Bool { account ?? (id == "account") }
}

/// Every way a navigation can resolve (design doc §3). Parsed from the wire
/// at the bridge boundary — unknown strings become nil and degrade to
/// inline (design doc §9's tolerance rule), so new server vocabulary never
/// breaks an old app.
public enum ShellPresentation: String, Codable, Sendable {
    case inline, push, sheet, popover, dismiss, external, root
}

/// Everything a screen can tell its orchestrator, as ONE stream — the
/// normalized event the interfaces doc (§5) promises. Sync policy questions
/// (navigationPolicy) stay separate because they demand an answer.
public enum ShellScreenEvent {
    /// A fresh state snapshot (bridge `state`).
    case state(ShellState)
    /// The bridge intercepted a data-shell link activation. The third value
    /// is the link's declared PARENT (`data-shell-under`): for a push
    /// that deep-links past its context, the screen to synthesize beneath
    /// the destination. Nil for everything else.
    case navigate(URL?, ShellPresentation, URL?)
    /// Finger-down on a push link — start loading early, if the resolver
    /// would simply load it.
    case prewarm(URL)
    /// The page scrolled: down (true) folds the bar, up unfolds it.
    case scroll(down: Bool)
    /// The page asked native to act (interfaces §5 `action`), with string
    /// params. No verbs exist on main; unknown names degrade to nothing (§9).
    case action(String, [String: String])
}

/// Semantic icon → SF Symbol. The server says `bubble`, `brain`, `gear`
/// (design doc §2), and each platform maps for itself. A name the map does
/// not know is used as an SF Symbol's own name when the system has one by
/// that name (`folder`, `person.2`); anything else is a circle.
public enum ShellIconMap {
    public static func symbol(for semantic: String?) -> String {
        if let mapped = mapped(semantic) { return mapped }
        if let name = semantic, isSystemSymbol(name) { return name }
        return "circle"
    }

    static func isSystemSymbol(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        #if canImport(UIKit)
        return UIImage(systemName: name) != nil
        #elseif canImport(AppKit)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #else
        return false
        #endif
    }

    private static func mapped(_ semantic: String?) -> String? {
        switch semantic {
        case "bubble": return "bubble.left.and.bubble.right"
        case "brain": return "brain"
        case "sparkles": return "sparkles"
        case "gear": return "gearshape"
        case "clock": return "clock"
        case "link": return "link"
        case "tools": return "wrench.and.screwdriver"
        case "grid": return "square.grid.2x2"
        case "plus": return "plus"
        case "pencil": return "pencil"
        case "trash": return "trash"
        // The phone header's roles. A menu is ⋯
        // here, the way the platform draws one (the web draws ≡).
        case "back": return "chevron.left"
        case "menu": return "ellipsis"
        case "inspector": return "sidebar.trailing"
        case "sidebar": return "sidebar.leading"
        case "close": return "xmark"
        case "more": return "ellipsis"
        case "account": return "person.crop.circle"
        // A drawer button, named by what it switches among (a tab's
        // section icon), drawn as the act of switching: the platform's
        // swap glyph, two panes trading places, which is neither a menu
        // nor a refresh. The tab beneath already says what.
        case "workspaces", "accounts": return "rectangle.2.swap"
        default: return nil
        }
    }
}

/// The place's mark for the bar: a picture (PNG bytes
/// the page drew of its logo or avatar), a picture's URL when the page
/// could not draw it, or a lettered badge's letter and colours.
public struct ShellMark: Equatable {
    public var image: Data?
    public var src: String?
    public var text: String?
    public var background: String?
    public var foreground: String?

    init?(_ dict: [String: Any]) {
        if let data = dict["image"] as? String, let comma = data.firstIndex(of: ","),
           let bytes = Data(base64Encoded: String(data[data.index(after: comma)...])) {
            image = bytes
        } else if let src = dict["src"] as? String {
            self.src = src
        } else if let text = dict["text"] as? String, !text.isEmpty {
            self.text = text
            background = dict["bg"] as? String
            foreground = dict["fg"] as? String
        } else {
            return nil
        }
    }
}
