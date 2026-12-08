import SwiftUI

/// What the app draws for one screen: its bar, the title in it, the way
/// back or out, the folds, the sections and the page's items. The bar is
/// drawn from this (`ScreenChrome`, a Mac's `SheetBar`), and the page is
/// told its `roles` as `data-shell-drawn` on `<html>`, so the two can not
/// disagree: a page hides a control of its own only when this says the
/// app drew it (protocol rule 2).
public struct ShellChrome: Equatable {
    /// Which platform's bar: a test on a Mac asks for an iPhone's.
    public enum Platform: Equatable, Sendable {
        case iOS, macOS

        public static var current: Platform {
            #if os(macOS)
            .macOS
            #else
            .iOS
            #endif
        }
    }

    /// The way back a screen wears.
    public enum Back: Equatable {
        case none
        /// A pushed screen's ‹: iOS's own, a Mac's drawn by the shell. Pops.
        case pop
        /// A root that loaded another page in place: ‹ goes to the page it
        /// showed before (`ShellLane.history`).
        case history
        /// A phone root's declared ‹ (`data-shell-item="back"`), which
        /// clicks the page's own control.
        case page(ShellHeaderItem)
    }

    /// The way out of a presented screen.
    public enum Close: Equatable {
        case none
        /// The app's own: ✕ on an iPhone and an iPad, Done on a Mac.
        case app
        /// The page's own close, drawn in the app's place.
        case page(ShellHeaderItem)
    }

    /// The bar is drawn over the screen (a phone's or iPad's navigation
    /// bar, a Mac window's toolbar, a Mac sheet's own bar).
    public var bar = false
    /// The bar's title; drawn only with the bar.
    public var title = ""
    /// The title opens the page's `<nav data-shell-menu>` as a native menu.
    public var titleMenu = false
    public var back: Back = .none
    public var close: Close = .none
    /// The close stands at the leading edge, apart from the page's items.
    public var closeLeads = false
    /// The button that pulls in the screen to the left (a phone's drawer).
    public var drawer = false
    public var sidebar: ShellHeaderItem?
    public var inspector: ShellHeaderItem?
    /// The sections are drawn natively: a phone's tab bar, a wide window's
    /// section switch.
    public var sections = false
    /// You, at a wide window's trailing edge.
    public var account = false
    /// The page's items the bar draws, in the page's order, after the
    /// budget.
    public var items: [ShellHeaderItem] = []
    /// The page's items the bar had no room for (lowest priority first
    /// out): the page keeps its own copies of these.
    public var dropped: [ShellHeaderItem] = []

    public init() {}

    /// What the page is told was drawn (`data-shell-drawn`), in a fixed
    /// order: the app's own parts by their role, then each of the page's
    /// items drawn by its `data-shell-item` name. A word with a space in
    /// it can not be a token and is left out.
    ///
    /// `bar`, `title`, `title-menu`, `back`, `close`, `drawer`, `sidebar`,
    /// `inspector`, `tabs`, `account`, then the items (`add`, `action`,
    /// `home`, …).
    public var roles: [String] {
        var out: [String] = []
        func add(_ role: String) {
            guard !role.isEmpty, !role.contains(where: { $0.isWhitespace || $0 == "\"" }), !out.contains(role) else { return }
            out.append(role)
        }
        if bar { add("bar") }
        if bar, !title.isEmpty { add("title") }
        if bar, titleMenu { add("title-menu") }
        switch back {
        case .none: break
        case .pop, .history: add("back")
        case .page(let item): add("back"); add(item.id)
        }
        switch close {
        case .none: break
        case .app: add("close")
        case .page(let item): add("close"); add(item.id)
        }
        if drawer { add("drawer") }
        if sidebar != nil { add("sidebar") }
        if inspector != nil { add("inspector") }
        if sections { add("tabs") }
        if account { add("account") }
        for item in items { add(item.id) }
        return out
    }

    /// Whether the screen has a way out the app drew: back, close, or (a
    /// root) the drawer or the sections to switch to.
    public var hasWayOut: Bool {
        back != .none || close != .none || drawer || sections
    }
}

/// The toolbar's budget (protocol rule 4): a bar holds what fits, and the
/// items it has no room for are dropped, lowest priority first, rather
/// than left to the system to bury in an overflow menu (a Mac's ››, an
/// iPhone's ⋯). The way back, the close, the folds, the drawer and the
/// title are never in it: they always stand.
public enum ShellToolbarBudget {
    /// An item's priority: `data-shell-priority`, else 0.
    public static func priority(_ item: ShellHeaderItem) -> Int { item.priority ?? 0 }

    /// The items that fit `room`, in the page's order, and the ones that
    /// did not. Higher priority stays; between equals, the one the page
    /// put first. A room of `.infinity` keeps everything.
    public static func fit(
        _ items: [ShellHeaderItem], room: CGFloat, cost: (ShellHeaderItem) -> CGFloat
    ) -> (kept: [ShellHeaderItem], dropped: [ShellHeaderItem]) {
        guard room.isFinite else { return (items, []) }
        let ranked = items.indices.sorted {
            let a = priority(items[$0]), b = priority(items[$1])
            return a != b ? a > b : $0 < $1
        }
        var used: CGFloat = 0
        var keep = Set<Int>()
        for i in ranked {
            let c = cost(items[i])
            if used + c <= room {
                used += c
                keep.insert(i)
            }
        }
        let kept = items.indices.filter { keep.contains($0) }.map { items[$0] }
        let dropped = ranked.filter { !keep.contains($0) }.map { items[$0] }
        return (kept, dropped)
    }

    /// Roughly how wide a line of words is at a size: the bar's estimate,
    /// on the generous side, so what it keeps fits.
    static func textWidth(_ text: String, size: CGFloat) -> CGFloat {
        CGFloat(text.count) * size * 0.58
    }

    /// One button's width in a bar: a picture's slot, or its words in a capsule.
    static func cost(_ item: ShellHeaderItem, platform: ShellChrome.Platform) -> CGFloat {
        let slot: CGFloat = platform == .macOS ? 40 : 44
        if item.icon != nil, item.id != "account" { return slot }
        let size: CGFloat = platform == .macOS ? 13 : 17
        return max(slot, textWidth(item.label, size: size) + 28)
    }
}

extension ShellStackModel {
    /// Where a screen stands in the stack, which decides its chrome.
    enum Place: Equatable {
        case root, pushed, sheet, popover, titlePopover, drawer, offstage
    }

    func place(of screen: ShellScreen) -> Place {
        if screen === popover { return popoverTitle != nil ? .titlePopover : .popover }
        if screen === sheet { return .sheet }
        for lane in lanes {
            if lane.root === screen { return .root }
            if lane.path.contains(where: { $0 === screen }) { return .pushed }
            if lane.drawer === screen { return .drawer }
        }
        return .offstage
    }

    /// The chrome the app draws for a screen where it stands now. A screen
    /// with no bar of the shell's (the screen to the left, a popover under
    /// the title, one not in the stack) has none.
    public func chrome(for screen: ShellScreen, platform: ShellChrome.Platform = .current) -> ShellChrome {
        switch place(of: screen) {
        case .root: return chrome(for: screen, pushed: false, presented: false, platform: platform)
        case .pushed: return chrome(for: screen, pushed: true, presented: false, platform: platform)
        case .sheet, .popover: return chrome(for: screen, pushed: true, presented: true, platform: platform)
        case .titlePopover, .drawer, .offstage: return ShellChrome()
        }
    }

    /// The tabs a lane screen's bar reads: the top-most screen at or under
    /// it that has spoken, as `lineageTabs` reads them for the top one.
    func lineage(at screen: ShellScreen) -> (tabs: [ShellTab], hidden: Bool) {
        guard let lane = lanes.first(where: { $0.root === screen || $0.path.contains(where: { $0 === screen }) }) else {
            return (lineageTabs, lineageTabsHidden)
        }
        let screens = [lane.root] + lane.path
        let upTo = screens.firstIndex(where: { $0 === screen }).map { screens.prefix(through: $0) } ?? screens[...]
        for s in upTo.reversed() {
            if let state = s.state { return (state.tabs, state.tabsHidden) }
        }
        return (lane.id == visibleLaneID ? fallbackTabsForChrome : [], false)
    }

    /// The root's earlier pages, when the screen is a lane's root.
    func rootHistory(of screen: ShellScreen) -> [URL] {
        lanes.first(where: { $0.root === screen })?.history ?? []
    }

    /// The chrome for a screen as a root, a pushed screen or a presented
    /// one, on a platform: the one rule the bar is drawn by.
    func chrome(for screen: ShellScreen, pushed: Bool, presented: Bool, platform: ShellChrome.Platform) -> ShellChrome {
        var c = ShellChrome()
        let state = screen.state
        let header = state?.header
        let wide = wideLayout
        // A Mac's sheet and popover draw a bar of their own (`SheetBar`).
        let ownBar = presented && platform == .macOS
        let history = !pushed && !presented && !rootHistory(of: screen).isEmpty
        let pageChrome = wide && platform == .iOS && configuration.widePageChrome

        if ownBar {
            c.bar = true
        } else if pageChrome, !pushed, !presented, !history {
            c.bar = false // the page is its own chrome
        } else {
            // A root with a page behind it always has the bar its ‹ stands in.
            c.bar = pushed || platform == .macOS || header != nil || history
        }

        // The title, by the platform's rule for the bar it stands in.
        let wideBar = wide && !presented
        if ownBar {
            c.title = sheetTitle(document: state?.title, header: header?.title)
        } else if wideBar {
            c.title = wideTitle(document: state?.title, header: header?.title)
        } else if let name = header?.title, !name.isEmpty {
            c.title = titleTransform(name)
        } else {
            c.title = pushed ? titleTransform(state?.title ?? "") : ""
        }
        c.titleMenu = !ownBar && (state?.menu ?? []).contains(where: { !$0.items.isEmpty })

        // The sections: a phone's tab bar under a lane's screen, a wide
        // window's switch in its toolbar.
        let lineage = lineage(at: screen)
        let accountTab = lineage.tabs.first(where: \.isAccount)
        if !presented {
            if wide {
                c.sections = c.bar && lineage.tabs.filter { !$0.isAccount }.count > 1
            } else {
                c.sections = lineage.tabs.count > 1 && !lineage.hidden
            }
        }
        if wide, !presented, c.bar, let you = accountTab {
            let detail = (you.detail?.isEmpty == false ? you.detail : nil) ?? accountLabel
            c.account = !detail.isEmpty
        }

        // The way back.
        if !c.bar || presented {
            c.back = .none
        } else if pushed {
            c.back = .pop
        } else if history {
            c.back = .history
        } else if !wide, !hasDrawer(screen), let back = header?.back {
            c.back = .page(back)
        }
        c.drawer = c.bar && !pushed && !presented && hasDrawer(screen)

        // The folds, at a wide window's edges, and never in a sheet.
        if c.bar, wide, !presented {
            c.sidebar = state?.sidebarFold
            c.inspector = state?.inspectorFold
        }

        // The page's items, and the way out of a presented screen.
        let candidates: [ShellHeaderItem]
        if presented {
            candidates = header?.sheetItems ?? []
            // The page's own close stands in for the app's only where it
            // is drawn: a sheet leaves out a window's only item.
            if let own = header?.close, own.wideOnly != true {
                c.close = .page(own)
            } else {
                c.close = .app
            }
        } else if c.bar {
            let barPresent = wide || accountTab != nil
            candidates = (header?.trailing ?? []).filter { item in
                (wide ? item.toolbar == true : item.wideOnly != true) && !(item.id == "account" && barPresent)
            }
        } else {
            candidates = []
        }
        let room = toolbarRoom(for: c, screen: screen, pushed: pushed, presented: presented, platform: platform)
        let fitted = ShellToolbarBudget.fit(candidates, room: room) { ShellToolbarBudget.cost($0, platform: platform) }
        c.items = fitted.kept
        c.dropped = fitted.dropped
        c.closeLeads = presented && platform == .iOS && !c.items.isEmpty
        return c
    }

    /// How much width the bar leaves for the page's items, by an estimate
    /// of what else stands in it. Unbounded until the stack has been
    /// measured (`barWidth`).
    func toolbarRoom(for c: ShellChrome, screen: ShellScreen, pushed: Bool, presented: Bool, platform: ShellChrome.Platform) -> CGFloat {
        guard barWidth > 0 else { return .infinity }
        let slot: CGFloat = platform == .macOS ? 40 : 44
        let ownBar = presented && platform == .macOS
        if ownBar {
            // A Mac sheet's bar: the items, the title, Done; a popover's is narrower.
            let width: CGFloat = place(of: screen) == .popover ? 400 : 560
            let close: CGFloat = {
                if case .page(let own) = c.close { return ShellToolbarBudget.cost(own, platform: platform) }
                return 64
            }()
            let title = min(ShellToolbarBudget.textWidth(c.title, size: 13), width * 0.4)
            return max(0, width - 24 - 8 - close - title - 16)
        }
        if platform == .iOS, !wideLayout || presented {
            // A phone's bar, and any sheet on iOS: the title in the middle,
            // the items in the half beside it. An iPad's sheet is a form.
            let width = presented && wideLayout ? min(barWidth, 580) : barWidth
            let words = ShellToolbarBudget.textWidth(c.title, size: 17) + (screen.mark != nil ? 29 : 0) + (c.titleMenu ? 14 : 0)
            let title = min(words, ScreenChrome.compactTitleWidth(width))
            // With items, a sheet's ✕ moves to the leading edge, so the
            // trailing half is the items' alone.
            return max(0, (width - title) / 2 - 16 - 8)
        }
        // A wide window's toolbar: everything at the leading edge (the
        // window's buttons, the folds, ‹, the title), the section switch in
        // the middle, you and the inspector at the trailing edge.
        var used: CGFloat = 32
        if platform == .macOS { used += 78 } // the window's three buttons
        if c.back != .none { used += slot }
        if c.sidebar != nil { used += slot }
        if c.drawer { used += slot }
        if c.inspector != nil { used += slot }
        used += min(ShellToolbarBudget.textWidth(c.title, size: platform == .macOS ? 13 : 17), 320) + 24
        if screen.mark != nil { used += 29 }
        if platform == .macOS, pageUnderBar, screen.sidebarEdge > 0 { used += screen.sidebarEdge + 20 }
        if c.sections {
            let tabs = lineage(at: screen).tabs.filter { !$0.isAccount }
            used += tabs.reduce(0) { $0 + ShellToolbarBudget.textWidth($1.section ?? $1.label, size: 13) + 16 + 28 } + 16
        }
        if c.account {
            used += ShellToolbarBudget.textWidth(accountDetail, size: 13) + 16 + 40
        }
        return max(0, barWidth - used)
    }
}
