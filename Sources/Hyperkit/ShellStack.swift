#if os(iOS)
import SafariServices
#endif
import Network
import SwiftUI
import Combine
import WebKit

/// One tab's world: a root screen plus its push stack. Lanes are the unit
/// the glass bar switches between — each keeps its own navigation state,
/// scroll positions, and pushed screens while invisible (the
/// UITabBarController contract; a single shared browsing context "switches"
/// by navigating, which reads as pop-home-then-load — caught on camera).
public struct ShellLane: Identifiable {
    public let id = UUID()
    public var root: ShellScreen
    public var path: [ShellScreen] = []
    /// The declared tab this lane embodies — bound by its ROOT document's
    /// URL matching a declared tab href, never by pushed screens.
    public var boundTab: String?
    /// The screen to the left of the root, when its tab has one: the
    /// workspaces list beside a workspace, the switcher beside the account
    /// page. Made as soon as the root names it, kept alive and connected
    /// after, so it is current the moment it is pulled in.
    public var drawer: ShellScreen?
    /// The column to the right of a wide window's main screen, when the
    /// page in view declares one (`ShellPanes.inspector`): one screen per
    /// lane, taken to each page's own as the main screen moves.
    public var inspector: ShellScreen?
    /// Roots this lane showed before, most recent last: alive and
    /// connected, so going back to one is a swap, not a load. The server
    /// keeps each current; the shell only bounds how many there are
    /// (`ShellStackModel.keptLimit`).
    public var kept: [ShellScreen] = []
    /// A root on its way: loading off screen, to take the root's place once
    /// its page has drawn. The root in view stays until then, so a new page
    /// never shows blank, half drawn, or jumping to where it scrolls to.
    public var arriving: ShellScreen?
}

/// The screen orchestrator (design doc §3–§5): LANES of screens (one per
/// visited tab), sheet/popover slots, and the container-owned glass bar.
/// Screens are born from exactly three events (interfaces §4); this model
/// owns two of them — `navigate` messages and self-presenting documents —
/// and exposes hooks so the app can add the third (native intents).
/// What a window runs on, for the one measure of a wide window
/// (`ShellStackModel.isWide`).
public enum ShellDevice: Sendable {
    case mac, phone, pad

    @MainActor public static var current: ShellDevice {
        #if os(macOS)
        .mac
        #else
        UIDevice.current.userInterfaceIdiom == .phone ? .phone : .pad
        #endif
    }
}

@MainActor
public final class ShellStackModel: ObservableObject {
    public let origin: URL
    /// This window's model, by name: what a window it opens says of who
    /// asked (`ShellWindowRequest.opener`).
    public let id = UUID()
    /// What this window is for (`ShellWindowKind`). `main` until it is
    /// handed a request that says otherwise (`open(_:)`).
    @Published public private(set) var kind: ShellWindowKind = .main
    /// The window that asked for this one: where a page window's flow lands.
    public private(set) var opener: UUID?
    /// Whether one of a page window's pages has declared its flow, which
    /// makes a page that does not the landing (the popover's rule).
    private var pageFlow = false

    /// The models alive in this process, to find a window's opener by.
    private static let live = NSHashTable<ShellStackModel>.weakObjects()
    static func model(_ id: UUID?) -> ShellStackModel? {
        guard let id else { return nil }
        return live.allObjects.first { $0.id == id && !$0.stopped }
    }
    @Published public var lanes: [ShellLane] {
        // A pop, or a kept root back in view, says nothing new about its
        // page: the panes are told the main screen moved all the same.
        didSet { followMain() }
    }
    @Published public var visibleLaneID: UUID
    private var mainLaneID: UUID
    /// Last non-empty tab declaration — keeps the bar planted (and lets a
    /// tap highlight instantly) while a fresh lane's document loads.
    @Published private var fallbackTabs: [ShellTab] = []

    /// The main lane's root — the screen that boots the app, hosts sign-in
    /// landings, and anchors demos.
    public var root: ShellScreen { lanes[0].root }
    public var visible: ShellLane {
        lanes.first(where: { $0.id == visibleLaneID }) ?? lanes[0]
    }
    private func laneIndex(_ id: UUID) -> Int? { lanes.firstIndex(where: { $0.id == id }) }

    @Published public var sheet: ShellScreen? {
        didSet {
            if oldValue !== sheet, let old = oldValue {
                landingPresenter = nil
                warmReturned(old)
            }
        }
    }
    @Published public var popover: ShellScreen? {
        didSet {
            if popover == nil {
                popoverPending = nil
                popoverTitle?.titlePopover = nil
                popoverTitle = nil
            }
            if oldValue !== popover, let old = oldValue { warmReturned(old) }
        }
    }
    /// The screen whose bar's title opened the popover: the popover stands
    /// under that title, a popover on a phone too, sized to its page. Nil
    /// for any other popover, which keeps today's form (a sheet on a phone).
    @Published public internal(set) var popoverTitle: ShellScreen?

    // MARK: - Warm screens

    /// Destinations kept ready (`data-shell-warm`): a screen made ahead of
    /// time, loaded and connected, that presenting the URL takes instead
    /// of making one. One per URL, shared by every page that asks for it.
    struct Warm {
        let url: URL
        let present: ShellPresentation
        let screen: ShellScreen
    }
    private(set) var warm: [Warm] = []
    /// The most kept at once: each is a live web view and a connection.
    public static let warmLimit = 2

    /// Whether a screen is a warm one that is not on screen: it reports
    /// to no one and never counts as the top screen.
    func isIdleWarm(_ screen: ShellScreen) -> Bool {
        screen !== sheet && screen !== popover && warm.contains(where: { $0.screen === screen })
    }

    /// What the stack's pages ask to keep ready, the top screen's first:
    /// the visible lane's screens and the sheet.
    private var warmWanted: [(URL, ShellPresentation)] {
        var out: [(URL, ShellPresentation)] = []
        let screens = ([visible.root] + visible.path + [sheet].compactMap { $0 }).reversed()
        for screen in screens {
            for link in screen.state?.warm ?? [] {
                guard let url = link.url, let present = link.presentation,
                      url.isSameOrigin(as: origin), case .allow = decide(url),
                      !out.contains(where: { $0.0 == url })
                else { continue }
                out.append((url, present))
            }
        }
        return Array(out.prefix(Self.warmLimit))
    }

    /// Makes what is asked for and not kept, and lets go of what no page
    /// asks for any more (a warm screen on screen goes when it closes).
    func reconcileWarm() {
        guard !stopped else { return }
        let wanted = warmWanted
        for entry in warm where !wanted.contains(where: { $0.0 == entry.url && $0.1 == entry.present }) {
            if entry.screen !== sheet, entry.screen !== popover { entry.screen.stop() }
        }
        warm.removeAll { entry in !wanted.contains(where: { $0.0 == entry.url && $0.1 == entry.present }) }
        for (url, present) in wanted where !warm.contains(where: { $0.url == url && $0.present == present }) {
            let screen = makeScreen()
            screen.chromeInset = 0
            screen.offstage = true // waiting off screen (`ShellScreen.offstage`)
            screen.load(url)
            #if os(iOS)
            screen.warmAttach()
            #endif
            warm.append(Warm(url: url, present: present, screen: screen))
        }
    }

    /// The warm screen for a presentation, when one is kept and free.
    private func takeWarm(_ url: URL, _ present: ShellPresentation) -> ShellScreen? {
        guard let entry = warm.first(where: { $0.url == url && $0.present == present }),
              entry.screen !== sheet, entry.screen !== popover
        else { return nil }
        // Opened again before its restore came round: restore it now.
        if warmRestoring.contains(ObjectIdentifier(entry.screen)) { restoreWarm(entry.screen) }
        entry.screen.offstage = false
        return entry.screen
    }

    /// A warm screen closed: kept ready for next time, back at its URL if
    /// it went elsewhere while shown; stopped if no page asks for it now.
    /// Restored after the dismissal has finished, off screen: done at
    /// once, the switcher went back to its own page while it was still
    /// shrinking away, and redrew as it went.
    private func warmReturned(_ screen: ShellScreen) {
        reconcileWarm()
        guard warm.contains(where: { $0.screen === screen }) else { return }
        screen.offstage = true // waiting off screen again
        let id = ObjectIdentifier(screen)
        warmRestoring.insert(id)
        Task { @MainActor [weak self, weak screen] in
            // Kept: SwiftUI says when a dismissal begins, not when its
            // animation has ended; this bounds that animation.
            try? await Task.sleep(for: Self.warmRestoreDelay)
            guard let self, let screen, self.warmRestoring.contains(id), self.isIdleWarm(screen) else { return }
            self.restoreWarm(screen)
        }
    }

    /// How long a presentation takes to go away, after which a warm screen
    /// that closed is restored.
    static var warmRestoreDelay: Duration = .milliseconds(600)
    private var warmRestoring: Set<ObjectIdentifier> = []

    /// Back at its own URL if it went elsewhere while shown, and attached
    /// off screen again so it keeps painting.
    private func restoreWarm(_ screen: ShellScreen) {
        warmRestoring.remove(ObjectIdentifier(screen))
        if leavingPopover === screen { leavingPopover = nil }
        guard let entry = warm.first(where: { $0.screen === screen }) else { return }
        if !Self.sameAddress(screen.address, entry.url) { screen.load(entry.url) }
        #if os(iOS)
        screen.warmAttach()
        #endif
    }
    /// The screen the sheet was presented over: where its flow lands.
    /// A sheet over a pushed chat (its settings) lands on that chat, not
    /// on the main root beneath the whole stack (caught in the simulator,
    /// 2026-10-21: "Done" reloaded the threads list under the chat).
    private(set) weak var sheetPresenter: ShellScreen?
    /// The screen beneath that is loading a sheet's landing: the sheet
    /// stays up until this screen reports its new document, then goes.
    private var landingFailure: AnyCancellable?
    private weak var landingPresenter: ShellScreen? {
        didSet {
            landingFailure = landingPresenter?.$loadFailure.dropFirst().sink { [weak self, weak landingPresenter] failure in
                guard failure != nil else { return }
                // Published fires before assignment. Reveal the destination's
                // own retry card only while this handoff still owns the sheet.
                Task { @MainActor [weak self, weak landingPresenter] in
                    guard let self, let landingPresenter, self.landingPresenter === landingPresenter,
                          landingPresenter.loadFailure != nil else { return }
                    self.landingPresenter = nil
                    self.sheet = nil
                }
            }
        }
    }
    private var sheetPending: AnyCancellable?

    /// Whether the sheet's web view is hidden behind its wash: while a new
    /// document is on its way (it may be the flow's landing, which must
    /// never paint inside the sheet), and while the landing loads beneath.
    /// Whether the popover's page is hidden: its flow lands (a page of it
    /// declared `popover`) and it has begun going to a page it has not
    /// reported, which may be the landing. It is hidden until that page
    /// says whether it stays, and a landing closes it unseen.
    public var popoverConcealed: Bool {
        guard let popover, popoverDeclared else { return false }
        return popover.navigating && popover.state != nil
    }
    private var popoverPending: AnyCancellable?
    /// A popover's screen that landed and is going away: it stays hidden
    /// through its dismissal (it shows the landing), until it is restored
    /// off screen or presented again.
    private weak var leavingPopover: ShellScreen?

    /// Whether a presented screen's page is hidden now: the popover's
    /// while it may be going to its landing, and one that landed while
    /// it goes away.
    public func conceals(_ screen: ShellScreen) -> Bool {
        screen === leavingPopover || (screen === popover && popoverConcealed)
    }

    public var sheetConcealed: Bool {
        guard let sheet else { return false }
        return (sheet.documentPending && sheet.state != nil) || landingPresenter != nil
    }
    /// Non-nil while the in-app browser is presented (external links under
    /// `.inAppBrowser`). Identifiable for SwiftUI's sheet(item:).
    @Published public var externalURL: IdentifiedURL?

    /// The programmatic layer (design doc, "the layering law"). Declarations
    /// resolve through this — never around it.
    public var configuration = ShellConfiguration() {
        didSet { applyFace() }
    }

    /// The bar's own words, which UIKit draws rather than SwiftUI (the
    /// back button's label, a title the principal item does not cover),
    /// in the shell's face too, or the one place it would differ is the
    /// most-tapped control on a pushed screen. Appearance proxies, set
    /// whenever the family is named, before the next bar is made.
    private func applyFace() {
        #if os(iOS)
        guard let family = configuration.fontFamily else { return }
        let face = UIFontDescriptor(fontAttributes: [.family: family])
        let regular = UIFont(descriptor: face, size: 17)
        let semibold = UIFont(
            descriptor: face.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]]),
            size: 17)
        let bar = UINavigationBar.appearance()
        bar.titleTextAttributes = [.font: semibold]
        let button = UIBarButtonItem.appearance()
        for state in [UIControl.State.normal, .highlighted, .disabled] {
            button.setTitleTextAttributes([.font: regular], for: state)
        }
        #endif
    }

    /// One pending prewarmed screen (finger-down started its load); consumed
    /// by the matching push, replaced by the next prewarm, dropped on use.
    private(set) var prewarmed: (url: URL, screen: ShellScreen)?

    /// The screen a held link is previewing (`ShellScreen.peek`): taken by
    /// the presentation that opens it, stopped when the person lets go.
    private(set) var peeked: (url: URL, screen: ShellScreen)?

    /// A screen for where a held link goes, or nil for a URL the resolver
    /// would not simply load: a hold, like a touch-down, opens no browser
    /// and runs no interceptor.
    func peek(_ link: ShellScreen.PressedLink) -> ShellScreen? {
        guard !stopped, case .allow = decide(link.url) else { return nil }
        peeked?.screen.stop()
        let screen: ShellScreen
        if link.present == .push, let pending = prewarmed, pending.url == link.url {
            screen = pending.screen // loading since the finger came down
            prewarmed = nil
        } else {
            screen = makeScreen()
            if link.present != .push { screen.chromeInset = 0 } // over the bar, as it will open
            screen.offstage = true // a preview, until it opens (`ShellScreen.offstage`)
            screen.load(link.url)
            #if os(iOS)
            // Laid out at the window's size from its first frame, as a
            // screen that is opened is: a page that scrolls to its place
            // as it loads does so at the width it will be shown at.
            screen.warmAttach()
            #endif
        }
        peeked = (link.url, screen)
        return screen
    }

    /// The preview went away. Tapped, the link opens as it says, in the
    /// screen that was previewed; let go, that screen is done.
    func peekEnded(_ screen: ShellScreen, opening link: ShellScreen.PressedLink?, from source: ShellScreen?) {
        guard peeked?.screen === screen else { return }
        if let link, let source { follow(link.url, as: link.present, under: link.under, from: source) }
        // Not taken by what opened (or nothing did): that screen is done.
        if peeked?.screen === screen {
            peeked = nil
            screen.stop()
        }
    }

    /// Open a link the resolver allows, as the screen it was followed on
    /// has it open: a tap and a preview that was tapped go the same way.
    private func follow(_ url: URL, as present: ShellPresentation, under: URL?, from s: ShellScreen) {
        // From the screen to the left, a link opens on the main one.
        if let laneID = drawerLane(of: s) {
            navigateFromDrawer(url, as: present, laneID: laneID)
            return
        }
        // From the column to the right, a link opens as it would from the
        // main screen beside it: deeper is pushed there.
        if lanes.contains(where: { $0.inspector === s }) {
            self.present(url, as: present == .inline ? .push : present, under: under)
            return
        }
        // A sheet or a popover is a flow of its own: a page beneath
        // one of its pages is its next page, loaded in place (the
        // launch sheet's organizations, the store's listings).
        if present == .push, s === sheet || s === popover {
            s.load(url)
            return
        }
        let fromTitle = present == .popover && s.navigatedFromTitle
        self.present(url, as: present, under: under)
        if fromTitle, let shown = popover {
            popoverTitle = s
            s.titlePopover = shown
        }
    }

    /// The previewed screen for a URL about to be presented, if there is one.
    private func takePeeked(_ url: URL) -> ShellScreen? {
        guard let entry = peeked, entry.url == url else { return nil }
        peeked = nil
        entry.screen.offstage = false
        return entry.screen
    }

    /// The screen a finger-down began loading for a URL about to be
    /// presented, if there is one: it is shown now.
    private func takePrewarmed(_ url: URL) -> ShellScreen? {
        guard let pending = prewarmed, Self.sameAddress(pending.url, url) else { return nil }
        prewarmed = nil
        pending.screen.offstage = false
        return pending.screen
    }

    /// The keyboard displaces the glass bar (every chat app's rule): while
    /// it's up the bar leaves and the chrome inset goes to 0, so the
    /// composer keeps ONE constant gap to whatever sits beneath it — glass
    /// when idle, keyboard when typing. The page hears about it through
    /// the inset var only; CSS transitions do the animating.
    @Published public private(set) var keyboardVisible = false

    public func keyboardChanged(visible: Bool) {
        guard visible != keyboardVisible else { return }
        keyboardVisible = visible
        broadcastChromeInset()
    }

    /// The glass bar's measured reach: physical bottom edge → its top edge,
    /// reported by the view layer whenever the bar's geometry changes (a
    /// tab count change resizes it; a rotation moves the safe area). The
    /// container measures — it never assumes.
    private var barInset: CGFloat = 0

    public func barMeasured(inset: CGFloat) {
        guard inset != barInset else { return }
        barInset = inset
        broadcastChromeInset()
    }

    /// Whether the glass bar is drawn: a phone-shaped window whose
    /// lineage declares tabs, with no keyboard in its place. The view
    /// draws the bar by this, and the inset follows it.
    /// A bar is for switching: one tab alone draws none. Its screen to the
    /// left, if it names one (`data-shell-root`), is still there.
    /// A screen that hides the bar while it is on top
    /// (`data-shell-tabs="hidden"`, a chat) has none either: its composer
    /// sits on the safe area alone, and ‹ back brings the bar back.
    public var tabBarShown: Bool {
        !wideLayout && lineageTabs.count > 1 && !lineageTabsHidden && !keyboardVisible
    }

    /// What every page should currently pad by: the bar's reach while the
    /// bar is drawn, else nothing (no tabs, a wide window, the keyboard in
    /// its place). The last measured reach is kept for when it returns.
    var chromeInset: CGFloat { tabBarShown ? barInset : 0 }

    /// The inset the lanes' pages were last told, so a state that changes
    /// nothing sends nothing.
    private var broadcastInset: CGFloat = 0

    /// Lane screens pad by the bar; a sheet or popover covers it and pads
    /// by nothing.
    private func broadcastChromeInset() {
        let inset = chromeInset
        guard inset != broadcastInset else { return }
        broadcastInset = inset
        for lane in lanes {
            ([lane.root] + lane.path).forEach { screen in
                screen.chromeInset = inset
                screen.setChromeInset(inset)
            }
        }
    }

    public struct IdentifiedURL: Identifiable {
        public let id = UUID()
        public let url: URL
    }

    /// App-level wiring applied to every screen this stack creates
    /// (navigation policy, auth interception, …).
    public var configureScreen: ((ShellScreen) -> Void)?
    /// Nav-bar title derivation from a screen's reported title — apps strip
    /// their document-title suffixes here ("Thread — Acme" → "Thread").
    public var titleTransform: (String) -> String = { $0 }
    /// Fires on every state snapshot from any screen — the app layer's
    /// observation point (e.g. dismiss the sign-in sheet once signed in).
    public var onAnyState: ((ShellScreen, ShellState) -> Void)?

    public init(origin: URL, configuration: ShellConfiguration = ShellConfiguration()) {
        self.origin = origin
        self.configuration = configuration
        let main = ShellLane(root: ShellScreen(
            userAgentSuffix: configuration.userAgentSuffix, build: configuration.build,
            queries: configuration.queries, origin: origin, probes: configuration.probes))
        self.lanes = [main]
        self.visibleLaneID = main.id
        self.mainLaneID = main.id
        adopt(main.root)
        applyFace()
        watchReachability()
        Self.live.add(self)
    }

    /// The impatient path is the Retry button; THIS is the patient one —
    /// when the network path becomes satisfied, every screen stuck on a
    /// connectivity failure retries itself. Nobody should have to know
    /// which of their screens died while the elevator had no signal.
    private(set) var pathMonitor: NWPathMonitor?

    private func watchReachability() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                for lane in self.lanes {
                    ([lane.root] + lane.path)
                        .filter { $0.loadFailure != nil && $0.loadFailure != .hijacked && $0.loadFailure != .outdated }
                        .forEach { $0.retry() }
                }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
    }

    /// A cold start resumes where the person was, the way a browser reopens
    /// its tab (design doc §5, "the URL is the state"): the visible screen's
    /// URL, remembered on every state snapshot. Without it every launch
    /// loaded the origin's root, which the server answers for the ACTIVE
    /// session, and an account switch, which is a link into the other
    /// account's pages and never a session change, was forgotten the moment the app was quit.
    ///
    /// The place is the visible lane's root and up to `rememberedDepth`
    /// screens pushed over it, never a sheet or popover. The top one is
    /// asked for first; all of them load at once, as a push's covered
    /// screens do. A restored screen that answers with an HTTP error, or
    /// fails for a reason other than the network, is dropped and forgotten
    /// (`restoreFailed`): the person sees the screen beneath, not an error
    /// page, and the next launch does not try it again.
    public func start() {
        guard !stopped else { return }
        let rootURL = launchURL
        let path = launchPath
        let screens = path.map { _ in makeScreen() }
        for (screen, url) in zip(screens, path).reversed() { screen.restore(url) }
        if Self.sameAddress(rootURL, origin) { root.load(rootURL) } else { root.restore(rootURL) }
        if let i = laneIndex(visibleLaneID) { lanes[i].path.append(contentsOf: screens) }
    }

    /// Starts at a URL, not at the remembered place: a `main` window the
    /// app opens somewhere of its own. A URL of another origin starts at
    /// the origin.
    public func start(at url: URL) {
        guard !stopped else { return }
        root.load(url.isSameOrigin(as: origin) ? url : origin)
    }

    /// Starts as the window a request asked for
    /// (`ShellConfiguration.openWindow`): its kind and its opener are the
    /// request's, from before its first page loads.
    public func open(_ request: ShellWindowRequest) {
        guard !stopped else { return }
        kind = request.kind
        opener = request.opener
        start(at: request.url)
    }

    /// Closes this model's window. A page window is closed by its page
    /// (`dismiss`, its flow's landing); the app's own windows are the
    /// person's to close.
    var closeWindow: (ShellStackModel) -> Void = { model in
        #if os(macOS)
        model.root.webView.window?.close()
        #endif
    }

    /// A page window's flow reached its landing: the window goes, and the
    /// window that opened it shows the landing, as the screen under a
    /// sheet does. With that window gone too, the app is asked for a main
    /// window there.
    private func landFromPageWindow(_ url: URL, declared: String?) {
        let opener = Self.model(self.opener)
        closeWindow(self)
        if let opener {
            opener.land(url, declared: declared, beneath: opener.visible.path.last ?? opener.visible.root, holdingUp: false)
            #if os(macOS)
            opener.root.webView.window?.makeKeyAndOrderFront(nil)
            #endif
        } else if case .allow = decide(url) {
            configuration.openWindow?(ShellWindowRequest(url: url))
        }
    }

    /// The mirror of `start()`: the network monitor stops, every screen
    /// stops loading and lets go of its page's connection, and the sheet,
    /// popover and in-app browser close. A stopped model is done; to show
    /// another origin, make a new `ShellStackModel` for it and drop this
    /// one. Cookies are the shared store's and stay.
    public func stop() {
        guard !stopped else { return }
        stopped = true
        pathMonitor?.cancel()
        pathMonitor = nil
        let screens = allScreens + lanes.compactMap(\.drawer) + lanes.compactMap(\.inspector) + lanes.flatMap(\.kept) + lanes.compactMap(\.arriving)
            + [prewarmed?.screen, peeked?.screen].compactMap { $0 } + warm.map(\.screen)
        warm = []
        prewarmed = nil
        peeked = nil
        sheet = nil
        popover = nil
        externalURL = nil
        drawerLaneID = nil
        for screen in screens { screen.stop() }
    }

    /// Whether `stop()` has run.
    public private(set) var stopped = false

    /// Whether the bar has folded to its pill: scrolling down folds it,
    /// scrolling up or a tap unfolds it (the platform's own habit for a
    /// bar that should not be underfoot while a person reads).
    @Published public private(set) var barMinimized = false

    /// Who is acting, as the last root header said it (the email): the
    /// Mac toolbar's identity, on every screen.
    @Published public private(set) var accountLabel = ""

    /// A wide window (a Mac, an iPad 768 points and up): no bar, and no
    /// page items in the toolbar either. The page keeps its own masthead
    /// and rails, as in a browser; the toolbar carries the title, ‹ and ✕.
    /// A phone-shaped
    /// window (an iPhone, an iPad narrower than 768) keeps the bar. Set by
    /// the view from the window's width (`isWide`), the measure the page's
    /// own classes follow.
    @Published public var wideLayout: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }() {
        didSet {
            broadcastChromeInset()
            if wideLayout != oldValue { dropPanes() }
        }
    }

    /// A window that changed shape (an iPad's split view): the screen to
    /// the left was the phone's drawer or the split's sidebar, marked for
    /// one; it is made again for the other, and the column to the right
    /// goes until a wide page names it.
    private func dropPanes() {
        drawerLaneID = nil
        toldPanes = [:]
        for i in lanes.indices {
            for screen in [lanes[i].drawer, lanes[i].inspector].compactMap({ $0 }) { screen.stop() }
            lanes[i].drawer = nil
            lanes[i].inspector = nil
        }
        for lane in lanes { tellPanes(after: mainScreen(of: lane)) }
    }

    /// Whether the page's own account item is redundant: a phone's bar has
    /// an Account tab; a wide window keeps the web's masthead, with you
    /// top right.
    public var barPresent: Bool {
        if wideLayout { return true }
        return accountTab != nil
    }

    /// Whether a root's declared ‹ (the phone header's way back out) is
    /// drawn in the bar: on a phone, where the header hides under the
    /// bar; never on a wide window, whose toolbar is the masthead and
    /// whose rails are the way around, as a browser at that width shows
    /// no such header either. A pushed screen's ‹ is native's own and
    /// pops, on every window.
    public var pageBackInBar: Bool { !wideLayout }

    /// A wide window's title: the page's own, from its document. The phone header's title names
    /// the place a phone is in, the workspace, and that header is not
    /// the page's chrome at this width; the rail already names the
    /// workspace, so a page title that ends in it ("Memory: Ada's
    /// agent", the workspace pages' shape) drops that tail. A document
    /// with no title keeps the header's word.
    public func wideTitle(document: String?, header: String?) -> String {
        var title = titleTransform(document ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let header, !header.isEmpty, title.hasSuffix(": " + header) {
            title = String(title.dropLast(header.count + 2))
        }
        // A chat's header is the chat itself, and its document names the
        // workspace after it ("Morning brief: Harbor & Pine"): the bar says
        // the chat alone, since the rail already names the workspace.
        if let header, !header.isEmpty, title.hasPrefix(header + ": ") {
            title = header
        }
        if title.isEmpty, let header { title = titleTransform(header) }
        return title
    }

    /// The app's sections, for a wide window's toolbar switch: the bar's
    /// tabs without Account, which stands apart as you, top right, the
    /// way the web's masthead has Workspaces | Tools in the middle and
    /// you at its edge.
    public var sectionTabs: [ShellTab] { lineageTabs.filter { !$0.isAccount } }

    /// The tab that is you (`data-shell-account`, or the legacy id
    /// `account`), which stands apart from the sections.
    public var accountTab: ShellTab? { lineageTabs.first(where: \.isAccount) }

    /// You, for a wide window's toolbar: the Account tab's own word (the
    /// email, on every signed-in page), else the last root header's.
    public var accountDetail: String {
        if let detail = accountTab?.detail, !detail.isEmpty { return detail }
        return accountLabel
    }

    /// The lit section: the visible lane's tab when it has one, else
    /// whichever tab the page lights.
    public var activeSection: String? {
        if let bound = visible.boundTab, !(lineageTabs.first(where: { $0.id == bound })?.isAccount ?? (bound == "account")) { return bound }
        return sectionTabs.first(where: \.active)?.id
    }


    func pageScrolled(down: Bool) {
        // A wide window has no bar to fold. Folding it anyway redrew the
        // window on every change of direction, and its split's inspector
        // jumped to its widest and back.
        guard !wideLayout else { return }
        if barMinimized != down { barMinimized = down }
    }

    public func unfoldBar() {
        if barMinimized { barMinimized = false }
    }

    // MARK: - The screen to the left

    /// The lane whose drawer is open: the screen to the left of its root,
    /// pulled in from the edge or by the menu button. A tab with a `root`
    /// has one: the tab's own page (the workspaces list, the switcher) is
    /// the drawer, and the root is what the tab opens. Picking something in
    /// it swaps the main screen; adding something is a sheet over the main
    /// screen. Only a lane root has a drawer (a pushed screen's edge swipe
    /// pops), and only a phone-shaped window (a Mac's sidebar is the HIG's
    /// own version of this).
    @Published public private(set) var drawerLaneID: UUID?

    /// The drawer's page for a lane: its tab's href, when the tab names a
    /// root of its own.
    public func drawerURL(for lane: ShellLane) -> URL? {
        // A page window is its page: it has nothing to its left, whatever
        // a page loaded in it declares.
        if kind == .page { return nil }
        // A wide window: the sidebar the root's page declares as a page of
        // its own, beside it in a split. Before the root has said, the one
        // the last did, so a launch opens split rather than growing one.
        if wideLayout {
            // A root that has not answered (no server there, the network
            // gone) gets no split: its sidebar has nothing to show either.
            let remembered = lane.root.loadFailure == nil ? lastSidebarPane : nil
            let raw = lane.root.state.map { $0.panes.sidebar } ?? remembered
            return paneURL(raw)
        }
        guard
              let tab = lineageTabs.first(where: { $0.id == lane.boundTab }), tab.root != nil,
              let href = tab.href, let url = URL(string: href, relativeTo: origin)?.absoluteURL,
              url.isSameOrigin(as: origin)
        else { return nil }
        // The list itself as the root (a launch restored it, a person with
        // nothing to switch between): nothing to its left.
        let rootPath = lane.root.state.flatMap { URL(string: $0.url)?.path } ?? lane.root.requestedURL?.path
        if rootPath == url.path { return nil }
        return url
    }

    /// Whether this screen, as a lane's root, has a screen to its left.
    public func hasDrawer(_ screen: ShellScreen) -> Bool {
        // A wide window's is a split's sidebar, not a screen pulled in.
        guard !wideLayout, let lane = lanes.first(where: { $0.root === screen }) else { return false }
        return drawerURL(for: lane) != nil
    }

    /// The drawer's label, for its button: the section's word, plural
    /// (Workspaces, Accounts), where the tab names the place, singular.
    public func drawerLabel(_ screen: ShellScreen) -> String {
        guard let tab = drawerTab(screen) else { return "" }
        return tab.section ?? tab.label
    }

    /// The drawer button's picture: the thing you switch among (the
    /// squares, people), as the tab declares it; a sidebar glyph only
    /// when the tab declares none.
    public func drawerIcon(_ screen: ShellScreen) -> String {
        drawerTab(screen)?.sectionIcon ?? "sidebar"
    }

    private func drawerTab(_ screen: ShellScreen) -> ShellTab? {
        guard let lane = lanes.first(where: { $0.root === screen }) else { return nil }
        return lineageTabs.first(where: { $0.id == lane.boundTab })
    }

    /// The drawer screen, made on first use so a drag has something to
    /// pull in; `nil` when the lane has no drawer.
    @discardableResult
    public func prepareDrawer(_ laneID: UUID) -> ShellScreen? {
        guard let i = laneIndex(laneID) else { return nil }
        guard let url = drawerURL(for: lanes[i]) else {
            // A split's sidebar the root no longer declares goes, with its
            // connection; a phone's drawer is kept for the next pull.
            if wideLayout, let gone = lanes[i].drawer {
                lanes[i].drawer = nil
                gone.stop()
            }
            return nil
        }
        if let drawer = lanes[i].drawer {
            if drawer.requestedURL?.path != url.path { drawer.load(url) }
            return drawer
        }
        let drawer = makeScreen()
        drawer.isDrawer = true
        if wideLayout { drawer.pane = "sidebar" }
        drawer.load(url)
        #if os(iOS)
        drawer.warmAttach()
        #endif
        lanes[i].drawer = drawer
        return drawer
    }

    public func openDrawer(_ laneID: UUID) {
        guard laneID == visibleLaneID, visible.path.isEmpty, let drawer = prepareDrawer(laneID) else { return }
        drawer.setSuspended(false)
        // The page being covered gives up the keyboard: it would otherwise
        // stand over the drawer, typing into a page that is out of reach.
        #if os(iOS)
        visible.root.webView.endEditing(true)
        #endif
        drawerLaneID = laneID
    }

    public func openDrawer(for screen: ShellScreen) {
        if let lane = lanes.first(where: { $0.root === screen }) { openDrawer(lane.id) }
    }

    public func closeDrawer() {
        guard let id = drawerLaneID else { return }
        // The drawer stays connected: its page is current when pulled in
        // again, with nothing to reconnect or redraw.
        drawerLaneID = nil
    }

    /// A link followed in a drawer opens on the MAIN screen: a push
    /// becomes the lane's root (the workspace picked, the account
    /// switched to), a sheet rises over the root, and the drawer closes
    /// either way. The drawer shows one page; it is never navigated.
    private func navigateFromDrawer(_ url: URL, as present: ShellPresentation, laneID: UUID) {
        guard let i = laneIndex(laneID) else { return }
        // A wide window's sidebar stands beside the main screen: a row picked
        // there takes the main screen to it in place (its page's own live
        // navigation, one connection), back to the lane's root.
        if wideLayout {
            switch present {
            case .push, .inline, .root:
                lanes[i].path.removeAll()
                let root = lanes[i].root
                if let at = root.state.flatMap({ URL(string: $0.url) }), Self.sameAddress(at, url) { return }
                // A main page that never loaded has no live navigation to ask.
                if root.state == nil || root.loadFailure != nil { root.load(url) } else { root.go(url) }
            default:
                self.present(url, as: present)
            }
            return
        }
        switch present {
        case .push, .inline, .root:
            // The list stays until the page is ready to be seen: it slides
            // away onto a page already drawn.
            showRoot(url, in: i) { [weak self] in
                guard let self, let i = self.laneIndex(laneID) else { return }
                self.lanes[i].path.removeAll()
                self.closeDrawer()
            }
        default:
            closeDrawer()
            self.present(url, as: present)
        }
    }

    // MARK: - A wide window's panes

    /// The sidebar page the last root declared, so a launch opens split.
    /// One per server, and gone when its root stops declaring one.
    var lastSidebarPane: String? {
        get { UserDefaults.standard.string(forKey: "hyperkit.v2.sidebarPane." + origin.absoluteString) }
        set { UserDefaults.standard.set(newValue, forKey: "hyperkit.v2.sidebarPane." + origin.absoluteString) }
    }

    /// Whether the sidebar column stands beside the main screen: what a
    /// person folded stays folded.
    @Published public var sidebarColumns: NavigationSplitViewVisibility = .all {
        didSet {
            guard sidebarColumns != oldValue else { return }
            // A person opened or folded it: theirs now, and what does not
            // fit beside it is the other column.
            if !fitting {
                sidebarCrowded = false
                if sidebarColumns != .detailOnly { fit(keeping: .sidebar) }
            }
        }
    }

    /// The narrowest an iPad window is wide: the page's own breakpoint,
    /// the one that marks `shell-native` (`max-width: 767px`).
    public static let wideMinWidth: CGFloat = 768

    /// Whether a window is wide, by the one measure the app's layout and
    /// the page's classes share (`ShellScreen.markScript`): a Mac's window
    /// always; an iPhone's never, at any width; an iPad's from 768 points.
    /// It was the size class, so an iPad window of regular width under 768
    /// (a mini held upright, half of a large one's split) drew a wide
    /// window's chrome around a page marked for a phone.
    public static func isWide(width: CGFloat, device: ShellDevice) -> Bool {
        switch device {
        case .mac: return true
        case .phone: return false
        // Exactly where the page's query stops matching: a window 767.5
        // points wide is wide to both.
        case .pad: return width > wideMinWidth - 1
        }
    }

    // MARK: Columns that give way

    /// The narrowest the page between the columns is left by a column
    /// that can give way. A window narrower than its columns and this puts
    /// columns away, the inspector first, as a Mac's own apps do, and
    /// brings them back as it widens.
    /// On an iPad that is the pages' own phone breakpoint: narrower, the
    /// page between the columns would lay itself out as a phone's, and the
    /// inspector is not worth that. It is not a width the page is held
    /// to: the page is as wide as the split leaves it.
    #if os(macOS)
    public static let mainMinWidth: CGFloat = 400
    #else
    public static let mainMinWidth: CGFloat = 768
    #endif
    /// Whether the window's width alone folds the sidebar. A Mac's window
    /// is any width a person drags it to, and its own apps fold theirs. An
    /// iPad's is one of a few the system gives it, and the system shows
    /// the sidebar beside the page in each (and takes the split away
    /// itself where it will not): folded for width there, it went and
    /// came back with every turn of the tablet, and the split put it back
    /// regardless. There only an inspector a person opens folds it.
    /// Read off the platform; a test sets it to try the other's rule.
    var widthFoldsSidebar: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }()
    /// The window's width and the columns', as last measured.
    var windowWidth: CGFloat = 0
    var sidebarWidth: CGFloat = 280
    var inspectorWidth: CGFloat = 320
    /// Columns the window's width put away, not a person.
    @Published private(set) var inspectorCrowded = false
    private var sidebarCrowded = false
    private var fitting = false
    enum Column { case sidebar, inspector }

    /// Whether the inspector stands in the window: a person wants it and
    /// there is room.
    public var inspectorPresented: Bool { inspectorShown && !inspectorCrowded }

    /// A person opens or closes the inspector. Opened where it does not fit,
    /// the sidebar gives way to it.
    public func showInspector(_ shown: Bool) {
        inspectorShown = shown
        inspectorCrowded = false
        // Closed, the sidebar it folded has its room again.
        fit(keeping: shown ? .inspector : nil)
    }

    /// The window is this wide now.
    func fit(width: CGFloat) {
        guard width > 0 else { return }
        windowWidth = width
        fit(keeping: nil)
    }

    /// Puts away what does not fit and brings back what does, keeping the
    /// column a person just opened.
    func fit(keeping kept: Column?) {
        guard windowWidth > 0, splits(visible) else { return }
        fitting = true
        defer { fitting = false }
        let inspector = inspectorURL(for: visible) != nil && inspectorShown
        var sidebarOpen = sidebarColumns != .detailOnly
        var inspectorOpen = inspector && !inspectorCrowded
        func room() -> CGFloat {
            windowWidth - (sidebarOpen ? sidebarWidth : 0) - (inspectorOpen ? inspectorWidth : 0)
        }
        let order: [Column] = kept == .inspector ? [.sidebar, .inspector] : [.inspector, .sidebar]
        for column in order where room() < Self.mainMinWidth && column != kept {
            if column == .inspector, inspectorOpen { inspectorOpen = false; inspectorCrowded = true }
            // Where width alone does not fold it, only the inspector
            // standing beside it does.
            if column == .sidebar, sidebarOpen, widthFoldsSidebar || inspectorOpen {
                sidebarOpen = false; sidebarCrowded = true
            }
        }
        // Back in the order they went, the sidebar first.
        if sidebarCrowded, !sidebarOpen,
           room() - sidebarWidth >= Self.mainMinWidth || (!widthFoldsSidebar && !inspectorOpen) {
            sidebarOpen = true; sidebarCrowded = false
        }
        if inspectorCrowded, inspector, room() - inspectorWidth >= Self.mainMinWidth {
            inspectorOpen = true; inspectorCrowded = false
        }
        let columns: NavigationSplitViewVisibility = sidebarOpen ? .all : .detailOnly
        if columns != sidebarColumns { sidebarColumns = columns }
    }

    /// Whether the column to the right is open, where a page has one.
    @Published public var inspectorShown: Bool = UserDefaults.standard.object(forKey: "hyperkit.v2.inspectorShown") as? Bool ?? true {
        didSet { UserDefaults.standard.set(inspectorShown, forKey: "hyperkit.v2.inspectorShown") }
    }

    /// Whether a lane is drawn as a split: a wide window whose root's page
    /// declares its sidebar as a page of its own.
    public func splits(_ lane: ShellLane) -> Bool {
        wideLayout && drawerURL(for: lane) != nil
    }

    /// Whether the window in view is split: the page's own sidebar fold
    /// is the split's, then, not the page's.
    public var splitShown: Bool { splits(visible) }

    /// The main screen of a lane: what is pushed on top, else its root.
    func mainScreen(of lane: ShellLane) -> ShellScreen { lane.path.last ?? lane.root }

    /// Whether a screen is the main screen of a lane whose column to the
    /// right stands in the split.
    public func hasInspectorPane(_ screen: ShellScreen) -> Bool {
        lanes.contains { mainScreen(of: $0) === screen && $0.inspector != nil && inspectorURL(for: $0) != nil }
    }

    /// What a split's sidebar pane has in the toolbar over its own column:
    /// the items its page declares in its header, as any page declares
    /// them (`data-shell-item`). A tap clicks the pane's own control. Its
    /// folds are the split's, and the way back is not a pane's.
    public func paneItems(_ pane: ShellScreen?) -> [ShellHeaderItem] {
        guard wideLayout, let pane, pane.pane != nil else { return [] }
        return pane.state?.header?.trailing ?? []
    }

    /// The page to the right of a lane's main screen, as it declares it.
    public func inspectorURL(for lane: ShellLane) -> URL? {
        guard wideLayout else { return nil }
        return paneURL(mainScreen(of: lane).state?.panes.inspector)
    }

    /// A pane's address as a page declares it, when it is one the app loads
    /// as it would a tap: this origin, and no interceptor's.
    private func paneURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw, relativeTo: origin)?.absoluteURL,
              url.isSameOrigin(as: origin), case .allow = decide(url)
        else { return nil }
        return url
    }

    /// The column to the right, made or taken to the page the main screen
    /// declares: in place, as a live link would, once it has a page.
    @discardableResult
    func prepareInspector(_ laneID: UUID) -> ShellScreen? {
        guard let i = laneIndex(laneID) else { return nil }
        guard let url = inspectorURL(for: lanes[i]) else {
            // The main page names none: the column and its page go.
            if let gone = lanes[i].inspector {
                lanes[i].inspector = nil
                gone.stop()
            }
            return nil
        }
        if let inspector = lanes[i].inspector {
            let at = inspector.state.flatMap { URL(string: $0.url) } ?? inspector.requestedURL
            if at.map({ !Self.sameAddress($0, url) }) ?? true {
                if inspector.state != nil { inspector.go(url) } else { inspector.load(url) }
            }
            return inspector
        }
        let inspector = makeScreen()
        inspector.pane = "inspector"
        inspector.load(url)
        lanes[i].inspector = inspector
        return inspector
    }

    /// Where each lane's main screen was last said to be, to its panes.
    private var toldPanes: [UUID: String] = [:]
    /// Which screen each lane's panes last followed.
    private var followed: [UUID: ObjectIdentifier] = [:]

    private func followMain() {
        guard wideLayout else { return }
        for lane in lanes {
            let main = ObjectIdentifier(mainScreen(of: lane))
            if followed[lane.id] == main { continue }
            followed[lane.id] = main
            tellPanes(after: mainScreen(of: lane))
        }
    }

    /// After a screen reports a page: a main screen that moved tells the
    /// panes beside it where it is now ("main", `{url}`), and takes the
    /// column to the right to its page; a pane that just loaded is told
    /// where the main screen is.
    /// On a narrow screen (a phone) the drawer is told too: it is the
    /// sidebar there, pulled in from the edge, and lights the row for the
    /// page under it as a split's sidebar does.
    func tellPanes(after s: ShellScreen) {
        for lane in lanes {
            let main = mainScreen(of: lane)
            guard let url = main.state?.url else { continue }
            if main === s {
                if wideLayout { prepareInspector(lane.id) }
                if toldPanes[lane.id] == url { continue }
                toldPanes[lane.id] = url
                for pane in panesTold(lane) {
                    pane.deliver(from: "shell", name: "main", detail: ["url": url])
                }
            } else if panesTold(lane).contains(where: { $0 === s }) {
                s.deliver(from: "shell", name: "main", detail: ["url": url])
            }
        }
    }

    /// The panes told where a lane's main screen is: its sidebar and its
    /// inspector in a wide window; on a phone, its drawer.
    func panesTold(_ lane: ShellLane) -> [ShellScreen] {
        (wideLayout ? [lane.drawer, lane.inspector] : [lane.drawer]).compactMap { $0 }
    }

    /// A message on the bus between panes: from a pane of a lane to
    /// another of the same lane ("main", "sidebar", "inspector", or "*"
    /// for every other), as `{from, name, detail}`. A sheet or popover
    /// speaks for the lane in view. It never leaves the device.
    func route(from s: ShellScreen, to: String, name: String, detail: Any?) {
        let (role, targets) = busTargets(from: s, to: to)
        for screen in targets { screen.deliver(from: role, name: name, detail: detail) }
    }

    /// Who a message on the bus is from, and the screens it goes to.
    func busTargets(from s: ShellScreen, to: String) -> (String, [ShellScreen]) {
        // Only a screen standing in the window speaks: the main screen, a
        // pane beside it, or the sheet over it. A kept root, a screen
        // under a push, one warming off screen or a parked account's says
        // nothing to anyone.
        let lane: ShellLane, role: String
        if s === sheet || s === popover { (lane, role) = (visible, "sheet") }
        else if let l = lanes.first(where: { $0.drawer === s }) { (lane, role) = (l, "sidebar") }
        else if let l = lanes.first(where: { $0.inspector === s }) { (lane, role) = (l, "inspector") }
        else if let l = lanes.first(where: { mainScreen(of: $0) === s }) { (lane, role) = (l, "main") }
        else { return ("", []) }
        let panes: [(String, ShellScreen?)] = [("main", mainScreen(of: lane)), ("sidebar", lane.drawer), ("inspector", lane.inspector)]
        let targets = panes.compactMap { pane, screen -> ShellScreen? in
            guard let screen, screen !== s, to == "*" || to == pane else { return nil }
            return screen
        }
        return (role, targets)
    }

    /// How many roots a lane keeps alive beside the one in view. Each is a
    /// whole page with its connection: enough to flip between the few a
    /// person is working with, few enough to stay light.
    public static var keptLimit = 5

    /// How long a new root may take to draw before it is shown anyway.
    public static var arrivalLimit: Duration = .milliseconds(900)

    /// Put `url` in a lane's root. A root kept from before comes back as
    /// it stands (no load, no blank frame: its page stayed connected).
    /// Otherwise a new screen loads it off screen and takes the root's
    /// place once its page has drawn (`ShellScreen.drawn`), or after
    /// `arrivalLimit`. The root it replaces is kept. `then` runs as the
    /// root changes.
    private func showRoot(_ url: URL, in i: Int, then: @escaping () -> Void = {}) {
        let laneID = lanes[i].id
        if let waiting = lanes[i].arriving {
            if Self.sameAddress(waiting.address, url) { return }
            waiting.stop()
            lanes[i].arriving = nil
        }
        guard !Self.sameAddress(lanes[i].root.address, url) else { then(); return }
        if let j = lanes[i].kept.firstIndex(where: { Self.sameAddress($0.address, url) }) {
            // The kept one is shown: a head start the finger began for it
            // is not needed.
            if let pending = prewarmed, Self.sameAddress(pending.url, url) {
                prewarmed = nil
                pending.screen.stop()
            }
            setRoot(lanes[i].kept.remove(at: j), in: i)
            then()
            return
        }
        let next: ShellScreen
        if let seen = takePeeked(url) {
            next = seen // previewed: already loading, at the window's size
        } else if let pending = takePrewarmed(url) {
            // Loading since the finger came down on the drawer's row. Left
            // aside, it was a second, hidden copy of the page.
            next = pending
        } else {
            next = makeScreen()
            next.load(url)
            #if os(iOS)
            next.warmAttach(like: lanes[i].root)
            #endif
        }
        lanes[i].arriving = next
        Task { @MainActor [weak self, weak next] in
            await next?.drawn(within: Self.arrivalLimit)
            guard let self, let next, let i = self.laneIndex(laneID),
                  self.lanes[i].arriving === next else { return }
            self.lanes[i].arriving = nil
            self.setRoot(next, in: i)
            then()
        }
    }

    private func setRoot(_ next: ShellScreen, in i: Int) {
        // A root put aside keeps no hold on dictation: it follows the person
        // to the next screen (`ShellDictation`).
        lanes[i].kept.append(lanes[i].root)
        while lanes[i].kept.count > Self.keptLimit { lanes[i].kept.removeFirst().stop() }
        lanes[i].root = next
        // A root back in view (one kept from before comes back connected,
        // with no load to say so) is told a session runs, so its page may
        // take it.
        next.extensionsShown()
        // What the stack derives from the root in view, said again for a
        // root that spoke while it was kept or on its way.
        if let state = next.state {
            remember(state, of: next)
            rememberThemeColors(state.themeColors)
        }
        broadcastChromeInset()
    }

    /// Whether a lane is held out of view: its root is loading its first
    /// page and has not drawn it (`ShellScreen.arrived`). A root never
    /// asked to load has nothing to wait for.
    public func veils(_ lane: ShellLane) -> Bool {
        lane.root.requestedURL != nil && !lane.root.arrived
    }

    /// A split can be prepared before its root loads. Once the root
    /// arrives the split already reserves the sidebar's width. The pane
    /// can show its own progress without hiding a usable page.
    public func awaitsPane(_ lane: ShellLane) -> Bool {
        guard !lane.root.arrived, splits(lane), let pane = lane.drawer else { return false }
        return pane.requestedURL != nil && !pane.arrived
    }

    /// Whether a screen is a kept root that is not in view: it stays
    /// connected and keeps its own state, and says nothing to the stack.
    func isKept(_ screen: ShellScreen) -> Bool {
        lanes.contains { $0.arriving === screen || $0.kept.contains { $0 === screen } }
    }

    /// Let go of every kept root (memory is short). The roots in view stay.
    public func releaseKept() {
        for i in lanes.indices {
            for screen in lanes[i].kept { screen.stop() }
            lanes[i].kept = []
        }
    }

    /// The lane whose drawer this screen is, if it is one.
    func drawerLane(of screen: ShellScreen) -> UUID? {
        lanes.first(where: { $0.drawer === screen })?.id
    }

    /// Where the remembered URL lives; swapped in tests.
    public var defaults: UserDefaults = .standard
    // Versioned: a memory from before the stack was root + pushed screen
    // held a workspace as the root, which is the launch the shape fixes.
    static let rememberedURLKey = "hyperkit.v2.rememberedRoot"

    /// Before 0.4: the one screen pushed over the root. Read once, when
    /// no path has been saved, and cleared on the next save.
    static let rememberedTopKey = "hyperkit.v2.rememberedTop"
    /// The visible lane's pushed screens, bottom first, as an array of URLs.
    static let rememberedPathKey = "hyperkit.v2.rememberedPath"
    /// How many pushed screens a launch restores: the top ones.
    public static let rememberedDepth = 3

    /// Carry the remembered place from one origin to another, for an app
    /// whose one server is reached at more than one address (at home, and
    /// through a relay): the pages are the same pages, so a stack made at
    /// `new` opens where the one at `old` was. Call it before making that
    /// stack, on the defaults it will be given.
    public static func movePlace(in defaults: UserDefaults, from old: URL, to new: URL) {
        func moved(_ text: String) -> String {
            guard let url = URL(string: text), url.isSameOrigin(as: old),
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { return text }
            parts.scheme = new.scheme
            parts.host = new.host
            parts.port = new.port
            return parts.url?.absoluteString ?? text
        }
        for key in [rememberedURLKey, rememberedTopKey] {
            if let saved = defaults.string(forKey: key) { defaults.set(moved(saved), forKey: key) }
        }
        if let saved = defaults.stringArray(forKey: rememberedPathKey) {
            defaults.set(saved.map(moved), forKey: rememberedPathKey)
        }
    }

    /// The URL a cold start loads as the main lane's root: the remembered
    /// one when it is this origin's (a dev build pointed elsewhere, or a
    /// changed origin, starts at the root), else the origin itself.
    public var launchURL: URL {
        guard let saved = defaults.string(forKey: Self.rememberedURLKey),
              let url = URL(string: saved), url.isSameOrigin(as: origin)
        else { return origin }
        return url
    }

    /// The screen that was pushed over the root when the app was quit, to
    /// push again over it on launch, so ‹ still means the screen beneath.
    public var launchPushURL: URL? { launchPath.last }

    /// The screens pushed over the root when the app was quit, bottom
    /// first, to push again on launch, so ‹ still goes down through them.
    public var launchPath: [URL] {
        let saved = defaults.stringArray(forKey: Self.rememberedPathKey)
            ?? defaults.string(forKey: Self.rememberedTopKey).map { [$0] } ?? []
        let root = launchURL
        let urls = saved.compactMap(URL.init(string:))
            .filter { $0.isSameOrigin(as: origin) && !Self.sameAddress($0, root) }
        return Array(urls.suffix(Self.rememberedDepth))
    }

    /// Remember the visible lane's place: its root, and the screen pushed
    /// over it if one is (deeper pushes fold to the top one). A sheet or
    /// popover is a flow mid-way, not a place. A root is a place only when
    /// it is one of the bar's (a document with tabs): a flow's landing
    /// that a root loaded, or the sign-in wall, is not where a launch
    /// should open (2026-10-22: the app relaunched onto the checkout page,
    /// a door with no bar under it).
    func remember(_ state: ShellState, of screen: ShellScreen) {
        guard kind == .main else { return } // a page window is not a place
        guard let url = URL(string: state.url), url.isSameOrigin(as: origin) else { return }
        if screen === visible.root {
            guard !state.tabs.isEmpty else { return }
            defaults.set(state.url, forKey: Self.rememberedURLKey)
            rememberPath()
        } else if visible.path.contains(where: { $0 === screen }) {
            rememberPath()
        }
    }

    /// A push, a pop or a pushed page's new address rewrites the memory:
    /// the top `rememberedDepth` screens of the visible lane, by the
    /// address each shows (a redirect's destination once it reports).
    func rememberPath() {
        guard kind == .main else { return }
        let urls = visible.path.suffix(Self.rememberedDepth)
            .compactMap(\.address).filter { $0.isSameOrigin(as: origin) }.map(\.absoluteString)
        if urls.isEmpty {
            defaults.removeObject(forKey: Self.rememberedPathKey)
        } else {
            defaults.set(urls, forKey: Self.rememberedPathKey)
        }
        defaults.removeObject(forKey: Self.rememberedTopKey)
    }

    /// A pushed screen whose page turned out to be one a screen lower in
    /// its lane shows (a redirect to the root, a LiveView that mounts and
    /// navigates to the list because its record is gone) goes, and so does
    /// everything over it: the lower screen is shown, as a pop shows it,
    /// never the root pushed over the root.
    func collapse(_ screen: ShellScreen, onto state: ShellState) -> Bool {
        guard let url = URL(string: state.url),
              let i = lanes.firstIndex(where: { $0.path.contains(where: { $0 === screen }) })
        else { return false }
        let screens = [lanes[i].root] + lanes[i].path
        guard let at = screens.firstIndex(where: { $0 === screen }),
              let k = screens.prefix(at).lastIndex(where: { Self.sameAddress($0.address, url) })
        else { return false }
        lanes[i].path = Array(lanes[i].path.prefix(k))
        pathDidChange(lanes[i].id)
        if lanes[i].id == visibleLaneID { rememberPath() }
        return true
    }

    /// A restored screen did not answer with a page (`ShellScreen.restore`).
    /// A pushed one is dropped, so the screen beneath shows, and the saved
    /// path is rewritten without it. The main root falls back to the
    /// origin and forgets its saved place; the origin's own error is an
    /// ordinary error. True when the app takes it (the response is not
    /// shown).
    func restoreFailed(_ screen: ShellScreen, _ url: URL?) -> Bool {
        if let i = lanes.firstIndex(where: { $0.path.contains(where: { $0 === screen }) }) {
            lanes[i].path.removeAll { $0 === screen }
            pathDidChange(lanes[i].id)
            if lanes[i].id == visibleLaneID { rememberPath() }
            return true
        }
        if screen === lanes[0].root, let url, !Self.sameAddress(url, origin) {
            defaults.removeObject(forKey: Self.rememberedURLKey)
            Task { @MainActor in screen.load(self.origin) }
            return true
        }
        return false
    }

    /// The visible (top-most) screen: popover/sheet over pushes over lane root.
    public var top: ShellScreen { popover ?? sheet ?? visible.path.last ?? visible.root }

    /// The page's theme color, from the top screen — painted behind safe
    /// areas so the status-bar region matches the page, Safari-style.
    public var themeColor: Color? {
        (top.state?.themeColor ?? visible.root.state?.themeColor ?? root.state?.themeColor)
            .flatMap(Color.cssHex) ?? rememberedThemeColor
    }

    /// Where the last page's theme colours are kept, per origin.
    var themeColorsKey: String { "hyperkit.v2.themeColors " + origin.absoluteString }

    /// Keeps a page's `<meta name="theme-color">` tags for the next launch.
    func rememberThemeColors(_ colors: [ShellThemeColor]) {
        guard !colors.isEmpty, let data = try? JSONEncoder().encode(colors) else { return }
        if defaults.data(forKey: themeColorsKey) != data { defaults.set(data, forKey: themeColorsKey) }
    }

    /// The last page's theme colour, for the window before a page has
    /// painted (a launch, a screen still loading): its light and dark
    /// variants as one colour that follows the appearance. Nil when no
    /// page of this origin has said one.
    public var rememberedThemeColor: Color? {
        guard let data = defaults.data(forKey: themeColorsKey),
              let colors = try? JSONDecoder().decode([ShellThemeColor].self, from: data)
        else { return nil }
        return Self.themeColor(colors)
    }

    /// The colour for one appearance: a tag whose media names that
    /// scheme, else one with no media.
    static func themeColor(_ colors: [ShellThemeColor], dark: Bool) -> String? {
        let scheme = dark ? "dark" : "light"
        return colors.first(where: { ($0.media ?? "").contains("prefers-color-scheme: \(scheme)") })?.color
            ?? colors.first(where: { ($0.media ?? "").isEmpty })?.color
    }

    static func themeColor(_ colors: [ShellThemeColor]) -> Color? {
        let light = themeColor(colors, dark: false).flatMap(Color.cssHex)
        let dark = themeColor(colors, dark: true).flatMap(Color.cssHex)
        guard let light = light ?? dark, let dark = dark ?? Optional(light) else { return nil }
        #if os(iOS)
        return Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #else
        return Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light) })
        #endif
    }

    /// The chrome's tint: the page's CSS `accent-color`, from the top
    /// screen as the theme colour is. Nil (a page that sets none) leaves
    /// the app's own accent colour.
    public var accentColor: Color? {
        (top.state?.accentColor ?? visible.root.state?.accentColor ?? root.state?.accentColor)
            .flatMap(Color.cssHex)
    }

    /// The tab bar the STACK shows — chrome belongs to the container, not
    /// the screen, so the glass bar stays stationary while pushes slide
    /// beneath it (the native tab-bar contract; its per-screen ancestor
    /// vanished during every push, caught on camera). Rule: the top-most
    /// screen whose document has SPOKEN decides; a still-loading screen
    /// inherits the lineage's chrome until its own state arrives — at which
    /// point empty tabs dismiss the bar (chrome still follows the document,
    /// just with a settle instead of a blink).
    public var lineageTabs: [ShellTab] {
        if kind == .page { return [] } // one page: nothing to switch between
        for screen in ([visible.root] + visible.path).reversed() {
            if let state = screen.state { return state.tabs }
        }
        return fallbackTabs // fresh lane still loading: bar stays planted
    }

    /// Whether the top-most screen that has spoken hides the bar while it
    /// is on top (`<nav data-shell-tabs="hidden">`, UIKit's
    /// hidesBottomBarWhenPushed). The same rule as `lineageTabs`: a
    /// still-loading push keeps the bar of the screen beneath until its
    /// own state arrives, and a pop gives the bar back at once, the
    /// screen beneath having spoken long ago.
    public var lineageTabsHidden: Bool {
        for screen in ([visible.root] + visible.path).reversed() {
            if let state = screen.state { return state.tabsHidden }
        }
        return false
    }

    /// A bar tap SWITCHES lanes — it never navigates an existing document.
    /// Existing lane: swap visibility (its whole stack, pushes included, is
    /// exactly as the user left it). No lane yet: create one loading the
    /// DECLARED href (server-sent — the client still never routes).
    /// Re-tapping the visible tab pops its lane to root (iOS convention).
    /// With `page`, the lane lands on the tab's OWN page (its href: the
    /// switcher, the workspaces list) rather than its root: a wide
    /// window has no drawer to hold that page, so its toolbar's you opens
    /// the switcher the way the web's corner does, and a click on the
    /// section already lit opens its list the way the web's tab does.
    public func activateTab(_ id: String, page: Bool = false) {
        if page {
            activateTab(id)
            guard let tab = lineageTabs.first(where: { $0.id == id }), let href = tab.href,
                  let url = URL(string: href, relativeTo: origin)?.absoluteURL, url.isSameOrigin(as: origin),
                  let i = laneIndex(visibleLaneID), lanes[i].boundTab == id
            else { return }
            lanes[i].path.removeAll()
            if lanes[i].root.state.flatMap({ URL(string: $0.url)?.path }) != url.path,
               lanes[i].root.requestedURL?.path != url.path {
                lanes[i].root.load(url)
            }
            return
        }
        // Instant highlight while any lazy load happens.
        fallbackTabs = lineageTabs.map { tab in
            var t = tab
            t.active = (tab.id == id)
            return t
        }
        if let existing = lanes.first(where: { $0.boundTab == id }) {
            if existing.id == visibleLaneID {
                if let i = laneIndex(existing.id) {
                    lanes[i].path.removeAll()
                    // The tab names a root and the lane sits on the list
                    // instead (a launch restored it): the tap opens the
                    // root, the list goes to its left.
                    if let tab = lineageTabs.first(where: { $0.id == id }), let root = tab.root,
                       let url = URL(string: root, relativeTo: origin)?.absoluteURL,
                       url.isSameOrigin(as: origin), drawerURL(for: lanes[i]) == nil,
                       lanes[i].root.state.flatMap({ URL(string: $0.url)?.path }) != url.path {
                        lanes[i].root.load(url)
                    }
                }
            } else {
                switchLane(to: existing.id)
            }
            return
        }
        // The tab opens its root when it names one (a workspace, the
        // person's page); its own page is then the screen to the left.
        guard let tab = lineageTabs.first(where: { $0.id == id }),
              let href = tab.root ?? tab.href,
              let url = URL(string: href, relativeTo: origin)?.absoluteURL
        else { return }
        var lane = ShellLane(root: makeScreen())
        lane.boundTab = id
        lane.root.load(url)
        #if os(iOS)
        lane.root.warmAttach()
        #endif
        lanes.append(lane)
        switchLane(to: lane.id)
    }

    /// The in-app browser closed. Whatever round trip happened out there
    /// (checkout, external auth) has landed server-side by now — reload the
    /// screen beneath so the app reflects it. SFSafariViewController offers
    /// no other signal: it refuses custom schemes (caught on camera), and
    /// universal links are the eventual no-tap path. Covers success,
    /// cancel, and plain browsing with one rule.
    public func externalBrowserDismissed() {
        top.reload()
    }


    /// Server-driven native acts (interfaces §5 `action`). Verbs are a
    /// closed set; unknown names degrade to nothing (design doc §9). There are
    /// none on main: the checkout round trip's `open-external` and
    /// `dismiss-external` stayed on feat/apple-shell with the round trip,
    /// because an idle verb is something any page script can call
    /// (adversarial review, 2026-10-06).
    func handleAction(_ name: String, params: [String: String] = [:], origin: URL? = nil) {}

    private func switchLane(to id: UUID) {
        guard id != visibleLaneID else { return }
        closeDrawer()
        (visible.path.last ?? visible.root).setSuspended(true)
        visibleLaneID = id
        (visible.path.last ?? visible.root).setSuspended(false)
        unfoldBar() // the fold belonged to the lane just left
        broadcastChromeInset()
        reconcileWarm()
    }

    /// Lane ↔ tab binding: when a lane ROOT's document declares tabs and its
    /// URL matches one of the declared hrefs, that lane IS that tab —
    /// including the main lane on first entry, so the initial
    /// browsing context becomes (say) the Chats lane instead of a duplicate.
    /// A lane that navigates INLINE into another section rebinds; a stale
    /// lane holding that tab unbinds and is pruned (invisible, unbound,
    /// non-main lanes have no way back into the UI).
    private func bindLane(rootedAt screen: ShellScreen, state: ShellState) {
        guard let i = lanes.firstIndex(where: { $0.root === screen }),
              !state.tabs.isEmpty,
              let currentPath = URL(string: state.url)?.path
        else { return }
        // The lane is the tab whose declared href is this document, or,
        // failing that, the tab the document LIGHTS when no lane holds it
        // yet: a sign-in that lands straight in a person's one workspace
        // lights Workspaces without being the hub, and that lane is the
        // Workspaces lane (its root is where ‹ stops), not an orphan
        // beside a second one the tab would make.
        // The tab's href, or the root it names (the document a tab with a
        // drawer opens is its root, not its own page).
        let byURL = state.tabs.first(where: { tab in
            [tab.href, tab.root].compactMap { $0 }.contains { href in
                guard let url = URL(string: href, relativeTo: origin)?.absoluteURL,
                      url.isSameOrigin(as: origin)
                else { return false }
                return url.path == currentPath
            }
        })
        let byLight = state.tabs.first(where: { tab in
            tab.active && !lanes.contains(where: { $0.boundTab == tab.id && $0.root !== screen })
        })
        guard let match = byURL ?? byLight else { return }
        for j in lanes.indices where lanes[j].boundTab == match.id && j != i {
            lanes[j].boundTab = nil
            // The lane that holds the tab now is the main one, if the
            // displaced lane was: after an account switch the old
            // account's hub must not linger as the main lane with no
            // tab (2026-10-22).
            if lanes[j].id == mainLaneID { mainLaneID = lanes[i].id }
        }
        if lanes[i].boundTab != match.id { lanes[i].boundTab = match.id }
        let unused: (ShellLane) -> Bool = { [mainLaneID, visibleLaneID] lane in
            lane.boundTab == nil && lane.id != mainLaneID && lane.id != visibleLaneID
        }
        if lanes.contains(where: unused) { lanes.removeAll(where: unused) }
    }

    /// Each account's stacks: switching accounts is a link into the other
    /// account's pages, and the lanes that were not
    /// navigated are that account's sections, so they are PARKED, whole,
    /// with their pushes and scroll, and come back when a document under
    /// that account is in view again. Switching is a switch, not a reset:
    /// on a workspace in an account with three, switch to the account with
    /// one and back, and the workspace is where it was. Before this the other
    /// lanes were reloaded at the new account's hrefs (and before that kept
    /// the old account's pages: "the other workspaces and tools does not
    /// switch"). Only an account change parks: a redirect inside one
    /// account (Tools' overview answering for its tab) must not.
    ///
    /// The lane that carried the switch (the Account lane, its switcher
    /// gone to the other account's page) goes with the new account, and
    /// `bindLane` then gives it its tab there; a parked lane of that
    /// account holding the same tab is dropped, the fresh page wins. A
    /// switch from a pushed screen makes that page the lane's root: the
    /// old account's screens beneath it are not somewhere ‹ should go.
    private var parked: [String: [ShellLane]] = [:]
    private var parkedMain: [String: UUID] = [:]
    public private(set) var activeAccount: String?

    private func switchAccountLanes(from state: ShellState, reporter: ShellScreen) {
        guard let account = account(of: state) else { return }
        guard let was = activeAccount else {
            activeAccount = account
            return
        }
        guard account != was,
              let i = lanes.firstIndex(where: { $0.root === reporter || $0.path.contains(where: { $0 === reporter }) })
        else { return }
        var carried = lanes.remove(at: i)
        if carried.root !== reporter {
            carried.root = reporter
            carried.path.removeAll()
        }
        carried.boundTab = nil
        for lane in lanes { (lane.path.last ?? lane.root).setSuspended(true) }
        parked[was] = lanes
        parkedMain[was] = mainLaneID
        lanes = (parked.removeValue(forKey: account) ?? []) + [carried]
        mainLaneID = parkedMain.removeValue(forKey: account) ?? carried.id
        if !lanes.contains(where: { $0.id == mainLaneID }) { mainLaneID = carried.id }
        visibleLaneID = carried.id
        activeAccount = account
        unfoldBar()
    }

    /// The account a document belongs to: what the page says
    /// (`<meta name="shell:account">`), else, as legacy, the first tab
    /// href under a person, else the document's own URL.
    func account(of state: ShellState) -> String? {
        if let said = state.values["account"] ?? nil, !said.isEmpty { return said }
        for tab in state.tabs {
            if let href = tab.href, let url = URL(string: href, relativeTo: origin)?.absoluteURL,
               let id = Self.accountID(in: url) { return id }
        }
        return URL(string: state.url).flatMap(Self.accountID(in:))
    }

    /// The account a page is under: `/users/:id/…` or `/accounts/users/:id`.
    static func accountID(in url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "users"), i + 1 < parts.count, Int(parts[i + 1]) != nil {
            return parts[i + 1]
        }
        return nil
    }

    // MARK: - The one resolver

    /// EVERY navigation question funnels here: the WebKit delegate asks it
    /// before a document load, and bridge `navigate` messages ask it before
    /// acting on a declaration. Resolution order: interceptors (programmatic
    /// override) → cross-origin default → allow.
    public func decide(_ url: URL) -> ShellConfiguration.Decision {
        for interceptor in configuration.interceptors {
            if let decision = interceptor(url) { return decision }
        }
        // S2: page content can point anywhere — only web schemes proceed
        // past here. tel:/mailto:/etc. need an explicit interceptor claim.
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme)
        else { return .deny }
        // Same origin is scheme, host AND port, the web's own definition:
        // http:// or another port of our host is somewhere else.
        if !url.isSameOrigin(as: origin) { return .external }
        return .allow
    }

    /// Acts on a decision. `.allow` means the caller proceeds normally.
    /// Returns whether the shell consumed the navigation.
    @discardableResult
    public func perform(_ decision: ShellConfiguration.Decision, url: URL) -> Bool {
        switch decision {
        case .allow:
            return false
        case .external:
            #if os(iOS)
            switch configuration.externalLinks {
            case .inAppBrowser: externalURL = IdentifiedURL(url: url)
            case .systemBrowser: configuration.openExternally(url)
            }
            #else
            // macOS has no SFSafariViewController — external means the
            // user's browser, whatever the in-app preference says.
            configuration.openExternally(url)
            #endif
            return true
        case .deny:
            return true
        case .handle(let run):
            run()
            return true
        }
    }

    // MARK: - Screen birth & death

    public func present(_ url: URL, as present: ShellPresentation, under: URL? = nil) {
        // Declared "external" is a per-link override of the cross-origin
        // default — same programmatic path, forced input.
        if present == .external {
            perform(.external, url: url)
            return
        }
        switch present {
        case .window:
            // A window of the app's own where it opens them and the URL would
            // simply load here; anywhere else the page is a sheet.
            #if os(macOS)
            if let open = configuration.openWindow, case .allow = decide(url) {
                // Asked for from a page window, it is still the main
                // window's to land in.
                open(ShellWindowRequest(url: url, kind: .page, opener: kind == .page ? opener : id))
                return
            }
            #endif
            self.present(url, as: .sheet, under: under)
        case .push:
            // In a page window whose flow is declared a push is the flow's
            // next page, as in a sheet: it loads in place.
            if kind == .page, pageFlow {
                (visible.path.last ?? visible.root).load(url)
                return
            }
            // A deep-link push may declare its PARENT (`data-shell-under`,
            // the hub's thread rows name the workspace's threads
            // list, so back means "up" (that workspace's threads) rather
            // than "where I happened to come from" — and the glass bar,
            // which rides the parent's tab declaration, exists on this
            // path at all. The parent slides in beneath the destination
            // and loads while covered; popping resumes it. Skipped when
            // this lane's top IS the parent (the rail case): in-context
            // taps stay a single push.
            let lane = visible.path.last ?? visible.root
            let lanePath = lane.requestedURL?.path
                ?? (lane.state?.url).flatMap(URL.init(string:))?.path
            if let under, lanePath != under.path, url.path != under.path {
                let parent = makeScreen()
                parent.load(under)
                parent.setSuspended(true) // covered from birth
                lane.setSuspended(true)
                if let i = laneIndex(visibleLaneID) { lanes[i].path.append(parent) }
            }
            let screen: ShellScreen
            if let seen = takePeeked(url) {
                screen = seen // the preview becomes the screen
            } else if let pending = takePrewarmed(url) {
                screen = pending // already loading since finger-down
            } else {
                screen = makeScreen()
                screen.load(url)
            }
            #if os(iOS)
            // Paint DURING the slide, not after it (warmAttach doc).
            screen.warmAttach()
            #endif
            // Fully covered → drop its socket (design doc §5). Partial covers
            // (sheet/popover) stay live — that's the PubSub payoff.
            (visible.path.last ?? visible.root).setSuspended(true)
            if let i = laneIndex(visibleLaneID) { lanes[i].path.append(screen) }
        case .sheet:
            let screen: ShellScreen
            if let seen = takePeeked(url) {
                screen = seen // the preview becomes the sheet
            } else if let ready = takeWarm(url, .sheet) {
                screen = ready // loaded and connected ahead of time
            } else {
                screen = makeScreen()
                screen.chromeInset = 0 // over the bar, not under it
                screen.load(url)
                #if os(iOS)
                screen.warmAttach() // sheets paint during their slide-up too
                #endif
            }
            sheetPresenter = visible.path.last ?? visible.root
            sheet = screen
            // The stack redraws when the sheet's document comes and goes
            // (`sheetConcealed` reads the screen's own flag).
            sheetPending = screen.$documentPending.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        case .popover:
            let screen: ShellScreen
            if let seen = takePeeked(url) {
                screen = seen
            } else if let ready = takeWarm(url, .popover) {
                screen = ready
            } else {
                screen = makeScreen()
                screen.chromeInset = 0
                screen.load(url)
            }
            if leavingPopover === screen { leavingPopover = nil }
            popover = screen
            popoverPresenter = sheet ?? visible.path.last ?? visible.root
            popoverDeclared = screen.state?.present == ShellPresentation.popover.rawValue
            popoverPending = screen.$navigating.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        case .dismiss:
            dismissTop()
        case .inline, .external, .root:
            break // inline: the web view's own business; root: reserved
        }
    }

    /// Where a popover was opened from: where its flow lands.
    private weak var popoverPresenter: ShellScreen?
    /// Whether one of the popover's pages has declared `popover`, which
    /// makes its flow one that lands (see the state handler).
    private var popoverDeclared = false

    /// A sheet's or popover's flow reached its landing: the screen beneath
    /// loads it in place, or, when the landing declares `push` and lies
    /// beneath that screen's page (`/agents` to `/agents/9`), a new screen
    /// is pushed over it. A landing beside it (`/agents/9` to `/agents/2`)
    /// loads in place, so choosing another item never grows the stack.
    /// `holdingUp` keeps the sheet up, behind its wash, until the landing
    /// reports.
    private func land(_ url: URL, declared: String?, beneath presenter: ShellScreen, holdingUp: Bool) {
        // The landing was fetched by the presentation's web view, so the
        // cookies it set (the session, a closed target's gate pass) are in
        // the shared store but not yet in the root's process. A timer here
        // raced that sync and lost: the root asked for the landing without
        // the cookies, the gate answered, and the person sat on the gate
        // until a restart. So the screen beneath waits for the store itself.
        let settle = configuration.settleCookies
        let here = presenter.state.flatMap { URL(string: $0.url) } ?? presenter.requestedURL
        // A landing that a screen lower in the presenter's lane already
        // shows is a way back to it, not a page over the top one: the
        // switcher's Home, from an agent pushed over Home, popped to Home
        // rather than loading Home again with a back arrow to Home. The
        // screen resumes as a pop resumes it (`pathDidChange`).
        if let i = lanes.firstIndex(where: { $0.root === presenter || $0.path.contains(where: { $0 === presenter }) }) {
            let screens = [lanes[i].root] + lanes[i].path
            let top = screens.firstIndex(where: { $0 === presenter }) ?? screens.count
            if let k = screens.prefix(top).lastIndex(where: { Self.sameAddress($0.address, url) }) {
                if holdingUp { sheet = nil }
                lanes[i].path = Array(lanes[i].path.prefix(k))
                pathDidChange(lanes[i].id)
                return
            }
        }
        if declared == ShellPresentation.push.rawValue, let here, Self.isBeneath(url, here),
           let i = lanes.firstIndex(where: { $0.root === presenter || $0.path.contains(where: { $0 === presenter }) }) {
            let laneID = lanes[i].id
            let landing = makeScreen()
            if holdingUp { landingPresenter = landing }
            Task { @MainActor in
                await settle()
                landing.load(url)
                #if os(iOS)
                landing.warmAttach()
                #endif
                guard let j = self.laneIndex(laneID) else { return }
                (self.lanes[j].path.last ?? self.lanes[j].root).setSuspended(true)
                self.lanes[j].path.append(landing)
            }
        } else {
            if holdingUp { landingPresenter = presenter }
            Task { @MainActor in
                await settle()
                presenter.load(url)
            }
        }
    }

    /// Whether two URLs are one address: the same origin, path (a trailing
    /// slash aside) and query. The fragment is a place on the page.
    static func sameAddress(_ a: URL?, _ b: URL) -> Bool {
        guard let a, a.isSameOrigin(as: b) else { return false }
        func path(_ u: URL) -> String { u.path.hasSuffix("/") && u.path.count > 1 ? String(u.path.dropLast()) : (u.path.isEmpty ? "/" : u.path) }
        return path(a) == path(b) && (a.query ?? "") == (b.query ?? "")
    }

    /// Whether a URL is beneath a page, by the rule a link with no word
    /// pushes by: more path segments, under the page or under its parent.
    static func isBeneath(_ url: URL, _ base: URL) -> Bool {
        let here = base.path.split(separator: "/"), there = url.path.split(separator: "/")
        guard there.count > here.count else { return false }
        return zip(here.prefix(max(here.count - 1, 1)), there).allSatisfy { $0 == $1 }
    }

    /// Returns whether anything was actually dismissed — callers use the
    /// false case to degrade a `dismiss` link into plain navigation (main
    /// doc §8: no failure mode leaves a dead link).
    @discardableResult
    public func dismissTop() -> Bool {
        landingPresenter = nil
        if drawerLaneID != nil {
            closeDrawer() // the screen to the left goes first: Escape, a dismiss link in it
        } else if popover != nil {
            popover = nil
        } else if sheet != nil {
            sheet = nil
        } else if !visible.path.isEmpty {
            if let i = laneIndex(visibleLaneID) { lanes[i].path.removeLast() }
        } else if kind == .page {
            closeWindow(self) // the page is done: its window goes
        } else {
            return false
        }
        return true
    }

    /// Called by the view layer when a lane's NavigationStack pops via
    /// back/swipe — resume whatever is now on top of that lane, if visible.
    public func pathDidChange(_ laneID: UUID) {
        guard laneID == visibleLaneID else { return }
        (visible.path.last ?? visible.root).setSuspended(false)
        // A pop off a screen that hid the bar brings it back, and the
        // pages pad by it again.
        broadcastChromeInset()
        reconcileWarm() // the page popped asked for its own
    }

    private func makeScreen() -> ShellScreen {
        let screen = ShellScreen(
            userAgentSuffix: configuration.userAgentSuffix, build: configuration.build,
            queries: configuration.queries, origin: origin, probes: configuration.probes)
        adopt(screen)
        return screen
    }

    /// A response that names `sheet` or `popover` (design doc §3 source 2)
    /// becomes that presentation over the screen that asked, which keeps
    /// the page it was on: the sign-in wall's redirect lands as a sheet
    /// over the workspace, never as a flash in the main window. Only a
    /// screen that already shows a document can be presented over; a cold
    /// start's first document stays the root, full screen, as a browser
    /// shows it. True means the screen must cancel its own load.
    @discardableResult
    func presentFromResponse(_ screen: ShellScreen, _ present: ShellPresentation, _ url: URL) -> Bool {
        // The screen in view, whichever lane it is: it was the MAIN lane's
        // root, so a door opened from the Account lane's root (Add another
        // account) loaded inline, full screen, with no ✕ (2026-10-22).
        let fromDrawer = (drawerLaneID != nil || splits(visible)) && screen === visible.drawer
        let fromPane = fromDrawer || (screen === visible.inspector && visible.inspector != nil)
        guard screen === visible.root || visible.path.contains(where: { $0 === screen }) || fromPane,
              screen.state != nil
        else { return false }
        switch present {
        case .sheet, .popover:
            guard sheet == nil, popover == nil else { return false }
            // Add another account, from the switcher to the left: the sheet
            // rises over the main screen and the drawer closes.
            if fromDrawer { closeDrawer() }
            self.present(url, as: present)
            return true
        case .external:
            // Content, not the application (the site's marketing pages say
            // so on their response): it opens outside the shell, as a
            // cross-origin link does, and the screen keeps its page. The
            // resource's own word, so no link has to know.
            return perform(.external, url: url)
        default:
            return false
        }
    }

    /// Every screen alive in the shell: lane roots and their pushes, the
    /// sheet, the popover.
    public var allScreens: [ShellScreen] {
        lanes.flatMap { [$0.root] + $0.path } + [sheet, popover].compactMap { $0 }
    }

    /// The app going to the background and coming back. A phone suspends
    /// the app and every screen's socket drops with it; on return each
    /// page reconnects on its own, but on its own schedule, with backoff,
    /// and that is the "Reconnecting…" blip. Told to resume, every page
    /// connects at once (`ShellScreen.setSuspended`), before a person has
    /// looked for it.
    public func setSuspended(_ suspended: Bool) {
        // Warm screens too: they must be current when shown.
        // Warm screens, kept roots and the screens to the left too: they
        // must be current when shown.
        let offscreen = warm.map(\.screen).filter(isIdleWarm) + lanes.flatMap(\.kept) + lanes.compactMap(\.arriving) + lanes.compactMap(\.drawer)
            + lanes.compactMap(\.inspector)
        // Dictation goes on in the background: the app is put away, not
        // the screen (protocol: "Dictation").
        for screen in allScreens + offscreen { screen.setSuspended(suspended, keepsDictation: true) }
    }

    private func adopt(_ screen: ShellScreen) {
        // A screen born now pads by the chrome that exists now; the ack
        // hands the page this number (ShellScreen.ackChrome).
        screen.chromeInset = chromeInset
        screen.restoreFailed = { [weak self] s, url in self?.restoreFailed(s, url) ?? false }
        // The WebKit delegate's policy question routes through the SAME
        // resolver as declarations — one path (design doc, layering law).
        screen.navigationPolicy = { [weak self, weak screen] url in
            guard let self else { return true }
            // A warm screen off screen has no say beyond loading its own
            // origin: it never opens a browser or runs an interceptor.
            if let screen, self.isIdleWarm(screen) {
                if case .allow = self.decide(url) { return true }
                return false
            }
            return !self.perform(self.decide(url), url: url)
        }
        // The screen is held weakly: this closure lives on the screen, and
        // holding it here kept every screen alive, with its web view and
        // the page's connection, after the stack let it go.
        screen.authenticate = configuration.authenticate
        screen.trustServer = configuration.trustServer
        if !configuration.formAccessoryBar { screen.removeFormAccessoryBar() }
        // A link asked for in a new window: the app's window, when it
        // opens one and the resolver would simply load the URL here.
        screen.openWindow = { [weak self] url in
            guard let self, let open = self.configuration.openWindow, case .allow = self.decide(url) else { return false }
            open(ShellWindowRequest(url: url, kind: .main, opener: self.id))
            return true
        }
        screen.presentFromResponse = { [weak self, weak screen] present, url in
            guard let self, let screen else { return false }
            return self.presentFromResponse(screen, present, url)
        }
        screen.peek = { [weak self] link in self?.peek(link) }
        screen.peekEnded = { [weak self, weak screen] seen, link in self?.peekEnded(seen, opening: link, from: screen) }
        // The window derives its title and theme from the last report it
        // heard. A hidden page may have received other reports in between.
        var lastReport: ShellState?
        screen.onEvent = { [weak self] s, event in
            guard let self else { return }
            // A warm screen off screen keeps its state for when it shows
            // and says nothing to the stack.
            if self.isIdleWarm(s) || self.isKept(s) { return }
            // So does one that is only a preview of where a link goes.
            if self.peeked?.screen === s { return }
            switch event {
            case .prewarm(let url):
                // A finger-down is not a tap: only a URL the resolver would
                // simply load may warm. Anything it would intercept, open
                // elsewhere or refuse waits for the real tap (adversarial
                // review, 2026-10-06: a touch opened a browser, or ran an
                // interceptor, with no click).
                guard self.prewarmed?.url != url, case .allow = self.decide(url) else { return }
                let warm = self.makeScreen()
                // Not shown until the tap: its page keeps to itself till
                // then (`ShellScreen.offstage`).
                warm.offstage = true
                warm.load(url)
                #if os(iOS)
                warm.warmAttach()
                #endif
                self.prewarmed = (url, warm)

            case .action(let name, let params):
                self.handleAction(name, params: params, origin: self.origin)

            case .navigate(let url, let present, let under):
                if present == .dismiss {
                    // Nothing to dismiss (a dismiss link on a root document)
                    // → degrade to plain navigation, never dead (§8).
                    if !self.dismissTop(), let url { s.load(url) }
                    return
                }
                guard let url else { return }
                // Interceptors + cross-origin defaults outrank the declared
                // presentation: a push to an intercepted URL stays intercepted.
                if self.perform(self.decide(url), url: url) { return }
                self.follow(url, as: present, under: under, from: s)

            case .bus(let to, let name, let detail):
                self.route(from: s, to: to, name: name, detail: detail)
            case .scroll(let down):
                if s === (self.visible.path.last ?? self.visible.root) { self.pageScrolled(down: down) }
            case .state(let state):
                if lastReport != state {
                    lastReport = state
                    self.objectWillChange.send()
                }
                if self.collapse(s, onto: state) { return }
                defer { self.reconcileWarm() }
                // A fold belongs to the page that was scrolled: the screen
                // in view got a new document, so the bar starts whole
                // (after an account switch it sat folded on a page nobody
                // had scrolled, 2026-10-22).
                if s === (self.visible.path.last ?? self.visible.root) { self.unfoldBar() }
                self.switchAccountLanes(from: state, reporter: s)
                self.bindLane(rootedAt: s, state: state)
                // The screen to the left is made as soon as the root names
                // it, so the first pull shows a page, not a load.
                if let lane = self.lanes.first(where: { $0.root === s }) {
                    if self.wideLayout, lane.id == self.mainLaneID, self.kind == .main {
                        self.lastSidebarPane = state.panes.sidebar
                    }
                    _ = self.prepareDrawer(lane.id)
                }
                self.tellPanes(after: s)
                self.remember(state, of: s)
                // The window's colour at launch is a main page's, never a pane's.
                if s.pane == nil { self.rememberThemeColors(state.themeColors) }
                // A lane root left the section its lanes belonged to (‹ out
                // of a workspace to the hub, from whichever tab): a document
                // with no tabs. The other lanes are that section's tab
                // pages; kept, the next workspace's Memory tab would show
                // this one's. The lane that left becomes the only lane, and
                // the main one: the hub now lives there.
                if state.tabs.isEmpty, self.lanes.count > 1,
                   let i = self.lanes.firstIndex(where: { $0.root === s }) {
                    let survivor = self.lanes[i]
                    self.lanes = [survivor]
                    self.mainLaneID = survivor.id
                    self.visibleLaneID = survivor.id
                }
                if !state.tabs.isEmpty, state.tabs != self.fallbackTabs,
                   s === self.visible.root || self.visible.path.contains(where: { $0 === s }) {
                    self.fallbackTabs = state.tabs
                }
                // The bar comes and goes with the tabs the lineage
                // declares; the inset goes with it.
                self.broadcastChromeInset()
                // Who is acting, from any header that says (the roots'): a
                // Mac's toolbar keeps identity top right on every screen,
                // pushed ones included.
                if let account = state.header?.items.first(where: { $0.id == "account" }),
                   !account.label.isEmpty, account.label != self.accountLabel {
                    self.accountLabel = account.label
                }
                // Sheet flows declare their own completion (design doc §3):
                // a sheet stays up while its DOCUMENTS declare
                // shell:present=sheet, and the first document that stops
                // declaring IS the landing — dismiss, settle past the
                // cross-web-view cookie sync, land the root there. The
                // server owns flow membership; the shell owns nothing but
                // this one rule (it replaced an app-side path predicate
                // that hardcoded which URLs live in which flow).
                // Every page of a sheet flow declares the sheet, the first
                // included: a flow that opens with a redirect (Add a
                // workspace: the launch page straight to the new workspace)
                // reports its landing as its first state, so "the first
                // document is the link's" was tried and reverted
                // (2026-10-22).
                // A popover's flow lands the same way once one of its
                // pages has declared `popover` (the switcher): a page that
                // does not is the landing, and the popover closes at once
                // while the screen beneath loads it. A popover whose pages
                // never declared it keeps loading its links inside, as
                // before.
                if s === self.popover, let url = URL(string: state.url) {
                    if state.present == ShellPresentation.popover.rawValue {
                        self.popoverDeclared = true
                    } else if self.popoverDeclared {
                        let presenter = self.popoverPresenter ?? (self.visible.path.last ?? self.visible.root)
                        self.popoverPresenter = nil
                        self.leavingPopover = s
                        self.popover = nil
                        self.land(url, declared: state.present, beneath: presenter, holdingUp: false)
                    }
                }
                // A page window's flow lands the same way: once a page of
                // it has declared the flow, a page that does not is the
                // landing, which the window that opened it shows.
                if self.kind == .page, s === self.root, self.sheet == nil, let url = URL(string: state.url) {
                    if state.present == ShellPresentation.sheet.rawValue {
                        self.pageFlow = true
                    } else if self.pageFlow {
                        self.landFromPageWindow(url, declared: state.present)
                        return
                    }
                }
                if s === self.sheet,
                   state.present != ShellPresentation.sheet.rawValue,
                   let url = URL(string: state.url) {
                    let presenter = self.sheetPresenter ?? self.root
                    self.sheetPresenter = nil
                    // The screen beneath loads the landing FIRST and the
                    // sheet stays up (showing the landing it fetched) until
                    // that screen reports its document; dismissing first
                    // showed the stale page beneath, then a blank, while it
                    // fetched.
                    self.land(url, declared: state.present, beneath: presenter, holdingUp: true)
                } else if s === self.landingPresenter {
                    self.landingPresenter = nil
                    self.sheet = nil
                }
                self.onAnyState?(s, state)
            }
        }
        configureScreen?(screen)
    }
}

/// The drop-in view: NavigationStack + sheet + popover, chrome per screen.
/// Each screen composes anywhere SwiftUI wants it — this is just the
/// default arrangement.
public struct ShellStack: View {
    @ObservedObject var model: ShellStackModel
    @Environment(\.scenePhase) private var scenePhase
    /// The tallest a sheet can be in this window: a sheet that fits its
    /// page never stands taller (`SheetFit`).
    @State private var sheetLimit: CGFloat = .infinity

    public init(model: ShellStackModel) { self.model = model }

    #if os(iOS)
    private func wide(_ container: GeometryProxy) -> Bool {
        ShellStackModel.isWide(
            width: container.size.width + container.safeAreaInsets.leading + container.safeAreaInsets.trailing,
            device: .current)
    }
    #endif

    /// How far the bar stands off the bottom: a phone's sits just above
    /// the home indicator; a Mac window has no indicator and the bar on
    /// its very edge was hard to see.
    private var barBottomInset: CGFloat {
        #if os(macOS)
        24
        #else
        4
        #endif
    }

    public var body: some View {
        GeometryReader { container in
        ZStack(alignment: .bottom) {
            // Every lane's NavigationStack stays ALIVE — visibility is
            // opacity, not existence, so each tab keeps its pushes and
            // scroll positions while hidden (the switcher contract).
            ForEach($model.lanes) { $lane in
                // Only the VISIBLE lane's chrome puts items in the bar: on a
                // Mac every lane's NavigationStack fed the one window
                // toolbar, so three titles stood in it at once, hidden
                // lanes' "Reconnecting…" included. The lanes themselves all live.
                LaneView(lane: $lane, model: model, width: container.size.width, safeArea: container.safeAreaInsets)
                .opacity(lane.id == model.visibleLaneID ? 1 : 0)
                .allowsHitTesting(lane.id == model.visibleLaneID)
                .onChange(of: lane.path) { _, _ in model.pathDidChange(lane.id); model.rememberPath() }
            }
            // Container chrome: OUTSIDE every lane, so pushes, pops, AND
            // lane switches all happen beneath a stationary bar. The
            // KEYBOARD displaces it — while typing, the bar leaves (and
            // the chrome inset goes to 0 with it) so the composer sits
            // one constant gap above the keyboard instead of hovering
            // over reserved glass space (caught on a phone).
            // A phone's bar. A Mac has no floating bar:
            // there the toolbar carries the sections as a segmented
            // control and the account as a button (ScreenChrome).
            if model.tabBarShown {
                GlassTabBar(
                    tabs: model.lineageTabs, minimized: model.barMinimized,
                    available: container.size.width - 32 // the 16pt gutters below
                ) { id in
                    if model.barMinimized { model.unfoldBar() } else { model.activateTab(id) }
                }
                    // Folded, the pill stands at the left edge, out of the
                    // way of what a person is reading.
                    .frame(maxWidth: .infinity, alignment: model.barMinimized ? .leading : .center)
                    // Close to the bottom, as the platform's own bars sit
                    // (the ZStack ends at the safe area, so this is above
                    // the home indicator, not on it).
                    .padding(.horizontal, 16)
                    .padding(.bottom, barBottomInset)
                    // The bar's reach, measured: from the physical bottom edge
                    // (the ZStack ends at the safe area; the web views run
                    // under it) to the bar's top. Re-reported on every change
                    // — the page pads by THIS, never by a constant.
                    .onGeometryChange(for: CGFloat.self) { bar in
                        container.size.height + container.safeAreaInsets.bottom
                            - bar.frame(in: .named("shell")).minY
                    } action: { inset in
                        model.barMeasured(inset: inset)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .coordinateSpace(name: "shell")
        #if os(iOS)
        // The window's width, the page's measure (ShellStackModel.isWide);
        // the web views run under the side insets, so those count.
        .onAppear { model.wideLayout = wide(container) }
        .onChange(of: wide(container)) { _, now in model.wideLayout = now }
        #endif
        #if os(macOS)
        // The faint line under the window's bar, the one that separates
        // it from everything else, drawn here at the top edge of the
        // content in the sidebar's own stroke: AppKit's own separator
        // never showed under the transparent title bar.
        .overlay(alignment: .top) {
            Rectangle().fill(.primary.opacity(0.1)).frame(height: 1).allowsHitTesting(false)
        }
        #endif
        .environment(\.shellContainerSize, container.size)
        .onGeometryChange(for: CGFloat.self) { _ in
            SheetFit.limit(container: container.size.height)
        } action: { limit in
            sheetLimit = limit
        }

        }
        // The shell's one face, set once here for everything under it:
        // every view that draws a word reads `\.shellConfiguration`, and
        // a text that names no style of its own gets the face at body.
        .environment(\.shellConfiguration, model.configuration)
        // The page's accent tints the chrome (the bar, toolbar items,
        // menu ticks); nil keeps the app's AccentColor.
        .tint(model.accentColor)
        .environment(\.font, model.configuration.font(.body))
        // Sleep and wake (see ShellStackModel.setSuspended).
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.setSuspended(false)
            case .background: model.setSuspended(true)
            default: break
            }
        }
        .animation(.snappy(duration: 0.25), value: model.lineageTabs)
        .animation(.snappy(duration: 0.25), value: model.lineageTabsHidden)
        #if os(iOS)
        // Memory is short: the kept roots go, the ones in view stay.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.releaseKept()
        }
        #endif
        .animation(.snappy(duration: 0.25), value: model.barMinimized)
        .animation(.snappy(duration: 0.25), value: model.keyboardVisible)
        #if os(iOS)
        // The keyboard's comings and goings are container knowledge; the
        // page only ever hears the inset var move.
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification
        )) { _ in model.keyboardChanged(visible: true) }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification
        )) { _ in model.keyboardChanged(visible: false) }
        #endif
        // A sheet or popover inherits the stack's theme until its own
        // document reports one, like a push does: the chat's settings
        // sheet slid up white over a paper page (caught in the simulator,
        // 2026-10-21).
        // A presented screen draws its page's header too (the chat's
        // settings sheet: its name and Done); `pushed: true` because the
        // sheet, like a push, has no page-drawn way back (the drag
        // indicator and Done are the ways out).
        .sheet(item: $model.sheet) { screen in
            SheetFit.Sheet(screen: screen, limit: sheetLimit, wide: model.wideLayout, leaving: model.sheet !== screen) {
                ShellScreenView(screen: screen, fallbackColor: model.themeColor)
                    // Behind its wash while a document is on its way and
                    // while the landing loads beneath: the landing never
                    // paints in the sheet.
                    .opacity(model.sheetConcealed ? 0 : 1)
                    // Its wash alone, on a slow link, was a blank sheet.
                    .overlay { SlowLoad(waiting: model.sheetConcealed && screen.loadFailure == nil) }
                    .modifier(ScreenChrome(screen: screen, model: model, pushed: true, presented: true))
            }
            // On the sheet, not on the page inside it: the ✕ stands in the
            // sheet's own bar, level with its title, rather than floating
            // over what the page says.
            .modifier(PresentedClose(screen: screen, model: model))
            // A presentation is a tree of its own: the accent set on the
            // shell does not reach it.
            .tint(model.accentColor)
        }
        // A popover the bar's title opened stands under that title
        // (ScreenChrome); this one is every other.
        .popover(item: Binding(
            get: { model.popoverTitle == nil ? model.popover : nil },
            set: { model.popover = $0 }
        )) { screen in
            NavigationStack {
                ShellScreenView(screen: screen, fallbackColor: model.themeColor)
                    .opacity(model.conceals(screen) ? 0 : 1)
                    .overlay { SlowLoad(waiting: model.conceals(screen) && screen.loadFailure == nil) }
                    .modifier(ScreenChrome(screen: screen, model: model, pushed: true, presented: true))
            }
            .tint(model.accentColor)
        }
        // SwiftUI honors ONE .sheet per view — a second silently shadows the
        // first (cost us the sign-in sheet in loop v4/v5, while the external
        // sheet kept working). Host this one on a separate background node.
        #if os(iOS)
        .background(
            Color.clear.sheet(
                item: $model.externalURL,
                onDismiss: { model.externalBrowserDismissed() }
            ) { identified in
                SafariView(url: identified.url)
                    .ignoresSafeArea()
            }
        )
        #endif
        .background((model.themeColor ?? Color.platformBackground).ignoresSafeArea())
    }
}

/// Draws its content again whenever a screen changes.
private struct Observing<Content: View>: View {
    @ObservedObject var screen: ShellScreen
    let content: () -> Content
    init(_ screen: ShellScreen, @ViewBuilder content: @escaping () -> Content) {
        self.screen = screen
        self.content = content
    }
    var body: some View { content() }
}

/// Keep a sliding drawer inside the horizontal safe edges. Its page
/// background and bottom controls already use the full window height.
struct DrawerClip: Shape {
    let top: CGFloat
    let bottom: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - top, width: rect.width,
                    height: rect.height + top + bottom))
    }
}

/// One lane: its NavigationStack, and the screen to the left of its root,
/// pulled in from the
/// leading edge or by the menu button, over a main screen that slides
/// with it and dims. The edge strip exists only on a lane root with a
/// drawer: a pushed screen's edge swipe is the native pop.
struct LaneView: View {
    @Binding var lane: ShellLane
    @ObservedObject var model: ShellStackModel
    let width: CGFloat
    let safeArea: EdgeInsets
    @State private var drag: CGFloat = 0
    /// How far the open drawer has been dragged back (negative), from its
    /// own content or the main screen beside it: the thumb pulls it in
    /// and out.
    @State private var closing: CGFloat = 0

    private var drawerWidth: CGFloat { min(width * 0.84, 360) }
    private var open: Bool { model.drawerLaneID == lane.id }
    private var canOpen: Bool { lane.path.isEmpty && model.drawerURL(for: lane) != nil }
    private var shift: CGFloat {
        open ? drawerWidth + min(max(closing, -drawerWidth), 0) : min(max(drag, 0), drawerWidth)
    }

    private var stack: some View {
        NavigationStack(path: $lane.path) {
            // Lazy lanes inherit the current theme while loading —
            // never a foreign black flash.
            ShellScreenView(screen: lane.root, fallbackColor: model.themeColor)
                // A root swapped for a kept one is another web view.
                .id(ObjectIdentifier(lane.root))
                .modifier(ScreenChrome(screen: lane.root, model: model, pushed: false, active: lane.id == model.visibleLaneID))
                .navigationDestination(for: ShellScreen.self) { screen in
                    ShellScreenView(screen: screen, fallbackColor: model.themeColor)
                        .modifier(ScreenChrome(screen: screen, model: model, pushed: true, active: lane.id == model.visibleLaneID))
                }
        }
    }

    var body: some View {
        // Drawn again as the root's page loads or fails: whether it splits
        // is the page's to say.
        Observing(lane.root) {
            // Not shown until its root's first page has drawn
            // (`ShellScreen.arrived`): the bar, the room it takes from the
            // page and the split are made from what the page declares, and
            // shown from the first byte each was a frame on screen (the
            // page under the status bar, then the bar, then an item the
            // connected page does not have). The window's own colour
            // stands meanwhile, as it did while nothing had come.
            // Read the root's readiness in the view observing the root.
            // A nested observation of the sidebar can leave the whole
            // split hidden until the sidebar publishes its next change.
            let veiled = model.veils(lane)
            split
                .opacity(veiled ? 0 : 1)
                .allowsHitTesting(!veiled)
                .overlay { SlowLoad(waiting: veiled) }
        }
    }

    @ViewBuilder private var split: some View {
        // A wide window whose page declares its sidebar as a page of its
        // own: the platform's split, the sidebar a person can resize and
        // fold, and the column to the right where the page has one.
        if model.splits(lane), let sidebar = lane.drawer {
            NavigationSplitView(columnVisibility: $model.sidebarColumns) {
                ShellScreenView(screen: sidebar, fallbackColor: model.themeColor, toTop: true, underBar: true, clear: true)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { if $0 > 0 { model.sidebarWidth = $0 } }
                    .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 440)
                    .id(ObjectIdentifier(sidebar))
                    .modifier(PaneItems(pane: sidebar, model: model, active: lane.id == model.visibleLaneID))
            } detail: {
                // The page between the columns keeps room to be read: past
                // this the window grows or a column gives way, never it.
                // Made again whenever its path changes. In a split the stack
                // shows a push as a column of its own, and a pop (the
                // window's ‹, a sidebar row taking the main screen back to
                // its root) emptied the path but left that column standing:
                // the popped page stayed, over a root no longer in the
                // window, until the app was quit (macOS 26).
                stack.id(lane.path.map(ObjectIdentifier.init))
                    .modifier(MainColumnFloor()).modifier(InspectorPane(lane: lane, model: model))
            }
            // Side by side at every width the split stands at: the page
            // beside the sidebar, never under it.
            .navigationSplitViewStyle(.balanced)
            .onChange(of: width, initial: true) { _, width in model.fit(width: width) }
            .onChange(of: model.inspectorURL(for: lane)) { model.fit(keeping: nil) }
        } else {
            drawn
                // A launch that remembers a split makes its sidebar at once,
                // rather than after the root's page has said.
                .task(id: model.wideLayout) {
                    if model.wideLayout, lane.drawer == nil { model.prepareDrawer(lane.id) }
                }
        }
    }

    private var drawn: some View {
        ZStack(alignment: .leading) {
            stack
            .offset(x: shift)
            .overlay {
                if shift > 0 {
                    Color.black
                        .opacity(0.28 * Double(shift / drawerWidth))
                        .ignoresSafeArea()
                        .onTapGesture { model.closeDrawer() }
                        .gesture(closeDrag)
                }
            }
            // The drawer, once made, stays in the window: shut, it stands
            // just past the leading edge. Taken out of the window, WebKit
            // counted its page as in the background, and iOS ends those
            // first when memory runs short: the screen a person goes back
            // to most often came back white and loaded again.
            if let drawer = lane.drawer {
                ShellScreenView(screen: drawer, fallbackColor: model.themeColor)
                    .frame(width: drawerWidth)
                    .offset(x: shift - drawerWidth)
                    // The leading safe edge can sit inside the window in
                    // landscape. Clip just the drawer to its travel area so
                    // it cannot cover the toolbar or peek past that edge.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipShape(DrawerClip(top: safeArea.top, bottom: safeArea.bottom))
                    // The clip keeps rows and controls clear of the camera.
                    // Only the page colour reaches the physical leading edge.
                    .background(alignment: .leading) {
                        if safeArea.leading > 0 {
                            Observing(drawer) {
                                drawer.canvasColor(fallback: model.themeColor)
                                    .frame(width: safeArea.leading)
                                    .offset(x: -safeArea.leading)
                                    .ignoresSafeArea(.container, edges: .vertical)
                                    .opacity(min(1, shift / safeArea.leading))
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    // A sideways drag on the drawer's own content pulls it
                    // back; the page keeps its vertical scroll.
                    .simultaneousGesture(closeDrag)
                    .allowsHitTesting(shift > 0)
                    .accessibilityHidden(shift == 0)
            }
            if canOpen, !open {
                Color.clear
                    .frame(width: 20)
                    .contentShape(Rectangle())
                    .gesture(openDrag)
            }
        }
        .animation(.snappy(duration: 0.28), value: open)
        .animation(.interactiveSpring(), value: drag)
        .animation(.interactiveSpring(), value: closing)
    }

    private var openDrag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if lane.drawer == nil { model.prepareDrawer(lane.id) }
                drag = value.translation.width
            }
            .onEnded { value in
                let far = value.translation.width > drawerWidth / 3 || value.predictedEndTranslation.width > drawerWidth
                drag = 0
                if far { model.openDrawer(lane.id) }
            }
    }

    private var closeDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let t = value.translation
                // Sideways, or already pulling: follow the finger. Mostly
                // vertical is the page scrolling, left alone.
                if closing != 0 || abs(t.width) > abs(t.height) {
                    closing = min(t.width, 0)
                }
            }
            .onEnded { value in
                let t = value.translation
                let far = closing != 0 && (t.width < -drawerWidth / 3 || value.predictedEndTranslation.width < -drawerWidth / 2)
                closing = 0
                if far { model.closeDrawer() }
            }
    }
}

/// What a split's sidebar says it has in the bar: drawn by the platform in
/// the part of the toolbar that stands over that column, where a Mac's and
/// an iPad's own apps keep the button that makes a new one of what the
/// sidebar lists. Only the lane in view draws them: a Mac window has one
/// toolbar and every lane is alive in it.
struct PaneItems: ViewModifier {
    @ObservedObject var pane: ShellScreen
    let model: ShellStackModel
    let active: Bool

    func body(content: Content) -> some View {
        content.toolbar {
            if active {
                // No placement of the trailing edge: left to the platform,
                // an item of the sidebar's column stands over that column,
                // where `.primaryAction` put it at the far end of the window.
                ToolbarItemGroup(placement: .automatic) {
                    ForEach(model.paneItems(pane)) { item in
                        Button {
                            pane.activate(item: item.id)
                        } label: {
                            if let icon = item.icon {
                                Label(item.label, systemImage: ShellIconMap.symbol(for: icon))
                            } else {
                                Text(item.label)
                            }
                        }
                        .help(item.label)
                    }
                }
            }
        }
    }
}

/// The room the page between the columns keeps. On a Mac a floor: the
/// window cannot be dragged narrower than its columns and this. On an iPad
/// none: the column is the width the split gives it and its page is laid
/// out at that. Held to a floor wider than its column there (768 beside a
/// sidebar in an 820 point window), the page ran out of both sides of the
/// column: its trailing edge past the window's, its leading edge under the
/// sidebar, where the web view counted it as covered and laid the page out
/// narrower still until its viewport was known.
private struct MainColumnFloor: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.frame(minWidth: ShellStackModel.mainMinWidth)
        #else
        content
        #endif
    }
}

/// The column to the right of a split's main screen, where the page in
/// view declares one (`ShellPanes.inspector`): the platform's inspector, a
/// person resizes and closes it, and the toolbar's button brings it back.
struct InspectorPane: ViewModifier {
    let lane: ShellLane
    @ObservedObject var model: ShellStackModel

    private var has: Bool { model.inspectorURL(for: lane) != nil && lane.inspector != nil }

    func body(content: Content) -> some View {
        content
            .inspector(isPresented: Binding(
                get: { has && model.inspectorPresented },
                set: { if has, $0 != model.inspectorPresented { model.showInspector($0) } }
            )) {
                Group {
                    if let inspector = lane.inspector {
                        ShellScreenView(screen: inspector, fallbackColor: model.themeColor, toTop: true, underBar: true)
                            .id(ObjectIdentifier(inspector))
                            .onGeometryChange(for: CGFloat.self, of: \.size.width) { if $0 > 0 { model.inspectorWidth = $0 } }
                    } else {
                        Color.clear
                    }
                }
                .inspectorColumnWidth(min: 260, ideal: 320, max: 520)
            }
            .toolbar {
                // A page that declares its own fold has it drawn by its
                // chrome, which toggles this one (`ScreenChrome`).
                if has, model.mainScreen(of: lane).state?.header?.inspector == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.showInspector(!model.inspectorPresented) } label: {
                            Label(model.inspectorPresented ? "Hide details" : "Show details", systemImage: "sidebar.right")
                        }
                        .help(model.inspectorPresented ? "Hide details" : "Show details")
                    }
                }
            }
    }
}

#if os(macOS)
/// Takes the line from under a window's title bar: a page that runs under
/// the toolbar draws its own edges.
struct NoTitlebarLine: NSViewRepresentable {
    /// The stack gives the window its line back as it draws its bar (when
    /// the toolbar arrives, when a screen changes), and says nothing when it
    /// does: the window is asked as it updates, and the line taken again
    /// only when it is back.
    final class Probe: NSView {
        private var watch: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watch { NotificationCenter.default.removeObserver(watch) }
            watch = nil
            guard let window else { return }
            window.titlebarSeparatorStyle = .none
            watch = NotificationCenter.default.addObserver(
                forName: NSWindow.didUpdateNotification, object: window, queue: .main
            ) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow else { return }
                    if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
                }
            }
        }

        deinit {
            if let watch { NotificationCenter.default.removeObserver(watch) }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.window?.titlebarSeparatorStyle = .none
    }
}
#endif

struct WideTitleWidth: ViewModifier {
    var wide: Bool

    func body(content: Content) -> some View {
        if wide {
            content
                .lineLimit(1)
                .frame(maxWidth: 320, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        } else {
            content
        }
    }
}

/// No wider than `max`, and no wider than what is inside. `frame(maxWidth:)`
/// also grows to the width it is offered, which left a short title centred
/// in a wide box and its mark stranded far to its left.
struct CappedWidth: ViewModifier {
    var max: CGFloat?

    func body(content: Content) -> some View {
        if let max {
            CapWidth(max: max) { content }
        } else {
            content
        }
    }
}

struct CapWidth: Layout {
    var max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(capped(proposal))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }

    func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: Swift.min(proposal.width ?? max, max), height: proposal.height)
    }
}

/// A screen's nav bar, drawn from the header its page declares (design doc
/// §5, "the header is read two ways"): the name and its line in the
/// middle, the way back leading, the page's controls trailing. Re-derived
/// on every state snapshot, so a LiveView rename re-titles the bar.
///
/// A root with no declared header keeps no bar (a marketing page, the
/// sign-in root). A pushed screen always has one: native's own back
/// button pops it, standing in for the page's ‹, so the page's back item
/// is not drawn twice. Every tap on an item clicks the page's control
/// (`ShellScreen.activate(item:)`): native never routes.
struct ScreenChrome: ViewModifier {
    @ObservedObject var screen: ShellScreen
    let model: ShellStackModel
    let pushed: Bool
    /// In a sheet or popover: the page's ‹ (its way back to the screen
    /// beneath) is drawn as ✕, which dismisses, since a sheet wears ✕
    /// only. A page that declares its own close keeps it.
    var presented: Bool = false
    /// Whether this screen's lane is the visible one: a hidden lane's
    /// chrome puts nothing in the bar (a Mac has one window toolbar for
    /// every lane).
    var active: Bool = true
    @Environment(\.shellConfiguration) private var type

    /// Whether the bar is a wide window's. A sheet is a narrow thing on any
    /// screen: on an iPad it is titled as a phone's is, by its own header,
    /// centred, not by the document of the page it lies over.
    private var wideBar: Bool {
        #if os(iOS)
        model.wideLayout && !presented
        #else
        model.wideLayout
        #endif
    }

    private var header: ShellHeader? { screen.state?.header }

    private var title: String {
        // A wide window is titled by its page's document, as a Mac window
        // is; the phone header names the place a phone is in.
        if wideBar { return model.wideTitle(document: screen.state?.title, header: header?.title) }
        if let name = header?.title, !name.isEmpty { return model.titleTransform(name) }
        // A page with no header is titled by its document.
        return model.titleTransform(screen.state?.title ?? "")
    }


    /// The toolbar's type: a phone's headline and body; a Mac's 13pt, the
    /// size its own window titles and toolbar words come in.
    private var titleFont: Font {
        #if os(macOS)
        type.font(size: 13, weight: .semibold, relativeTo: .headline)
        #else
        type.font(.headline, weight: .semibold)
        #endif
    }

    private var itemFont: Font {
        #if os(macOS)
        type.font(size: 13, weight: .medium, relativeTo: .body)
        #else
        type.font(.body, weight: .medium)
        #endif
    }

    /// The page's large title is on screen and says what the bar would:
    /// the bar's title steps aside for its own words only.
    private var headingShown: Bool {
        // The bar's title is HIDDEN until the page has spoken for its
        // heading, on every platform: shown on a guess, the old page's
        // title flashed in the bar on every sidebar click while the new
        // page was still loading. Then it shows
        // exactly when the heading is off screen, and nothing else moves
        // it.
        guard screen.headingKnown else { return true }
        return screen.headingVisible
            && screen.headingText.caseInsensitiveCompare(title) == .orderedSame
    }

    /// Where the title stands. On a phone, centred, with the way back at
    /// the leading edge and the page's action at the trailing one. On a wide
    /// window, leading, over the content it names, as a Mac app's window
    /// titles its content column, not the window (2026-12-10: centred over
    /// the whole window it stood over nothing in particular).
    private var titlePlacement: ToolbarItemPlacement {
        #if os(iOS)
        // An iPad's `.navigation` item went over the trailing column once
        // the sidebar was folded; the bar's leading edge keeps it there.
        titleLeads ? .topBarLeading : .principal
        #else
        titleLeads ? .navigation : .principal
        #endif
    }

    /// A wide window's title stands at the leading edge, over the column it
    /// names.
    private var titleLeads: Bool { wideBar }

    /// Where a sheet's ✕ stands: a Mac sheet's toolbar drops a
    /// `.primaryAction` item (the app's own report counted one item, the
    /// title, with the close declared), and keeps a cancellation action.
    /// On a phone it is at the trailing edge alone, and at the leading edge
    /// when the page puts its own action there (`ShellHeader.closeLeads`):
    /// ✕ beside Share was one slip from the other.
    private var closePlacement: ToolbarItemPlacement {
        #if os(macOS)
        .cancellationAction
        #else
        (header?.closeLeads ?? false) ? .topBarLeading : .primaryAction
        #endif
    }

    private var titleAlignment: HorizontalAlignment { titleLeads || marked ? .leading : .center }
    /// The place's mark stands beside the title: the title and its line
    /// then start at the mark, and the three are centred as one block. Each
    /// line centred on its own left the mark hanging off whichever was longer.
    private var marked: Bool { screen.mark != nil && !headingShown }
    /// What the mark and the gap after it take from a phone's title.
    private var markRoom: CGFloat { marked ? 29 : 0 }

    @Environment(\.shellContainerSize) private var container

    /// Every screen has the platform's bar once its page has spoken, header
    /// or none: the bar is the app's, never the page's to draw (0.36.0; a
    /// phone's root with no header was full screen, and its page drew its
    /// own top). Not before: an iPad's split drawn with its bar from the
    /// first frame left the middle column's page out of the window, white.
    /// A Mac's window always has it: it is what the window drags by.
    private var barShown: Bool {
        #if os(macOS)
        true
        #else
        pushed || header != nil || screen.state != nil
        #endif
    }

    /// The most a phone's centred title may take: the window less room for
    /// a button either side (‹ and the page's action).
    static func compactTitleWidth(_ window: CGFloat) -> CGFloat {
        max(window - 2 * 100, 120)
    }

    /// The title's menu, as the page declares it (`data-shell-menu`).
    private var menu: [ShellMenuGroup] { (screen.state?.menu ?? []).filter { !$0.items.isEmpty } }

    /// The bar's title: a native menu when the page declares one, which
    /// is in memory and opens with no load; a button when the title is a
    /// link; else words. Either way a choice clicks the page's own link.
    @ViewBuilder private var titleControl: some View {
        titleButton
            // The popover this title opened, under it: a popover on a
            // phone too, not a sheet.
            .popover(isPresented: Binding(
                get: { screen.titlePopover != nil },
                set: { if !$0 { model.popover = nil } }
            )) {
                if let shown = screen.titlePopover {
                    TitlePopover(screen: shown, model: model)
                }
            }
    }

    @ViewBuilder private var titleButton: some View {
        if !menu.isEmpty {
            Menu {
                TitleMenu(groups: menu, screen: screen)
            } label: {
                titleLabel(chevron: true)
            }
            .buttonStyle(.plain)
        } else if header?.titleHref != nil {
            Button {
                screen.activateTitle()
            } label: {
                // A title that opens a sheet or popover says so, as a
                // menu's does; one that goes somewhere does not.
                titleLabel(chevron: header?.titleOpens == true)
            }
            .buttonStyle(.plain)
        } else {
            titleLabel(chevron: false)
        }
    }

    private func titleLabel(chevron: Bool) -> some View {
        HStack(spacing: 7) {
            // The place's mark beside its name, as the page draws
            // it (a logo, an avatar, a lettered badge), floated up
            // with the title as the App Store floats an app's icon.
            if let mark = screen.mark, marked {
                MarkView(mark: mark)
            }
            VStack(alignment: titleAlignment, spacing: 1) {
                // The title, and only ever the title: no spinner, no
                // "Reconnecting…" (a word that came and went was
                // "jank"). Blank while the page's
                // own heading is on screen: the heading is the
                // large title, and the bar says it only once it
                // has scrolled away.
                HStack(spacing: 3) {
                    Text(title)
                        .font(titleFont)
                        // The title's own colour, also when it is a button
                        // or a menu, which the bar would tint or whiten.
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .modifier(WideTitleWidth(wide: wideBar))
                    // A title that opens a menu says so, as the
                    // platform's own title menus do.
                    if chevron {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .opacity(headingShown ? 0 : 1)
                // A phone's centred title stays between the bar's buttons:
                // a long one ran over ‹ (pushed, in a sheet).
                .modifier(CappedWidth(max: wideBar ? nil : Self.compactTitleWidth(container.width) - markRoom))
                // The page's line under the title (an agent's state),
                // on every window: it is what the title is doing now.
                if let sub = header?.subtitle, !sub.isEmpty {
                    Text(sub).font(type.font(.caption)).foregroundStyle(Color.secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .modifier(CappedWidth(max: wideBar ? 320 : Self.compactTitleWidth(container.width) - markRoom))
                }
            }
        }
        .animation(.easeInOut(duration: 0.18), value: headingShown)
    }

    func body(content: Content) -> some View {
        content
            // Nothing in the bar for a load or a dropped socket, ever: no
            // spinner and no
            // "Reconnecting…" in the title's place. The page's own reconnect pill is the one word on it.
            .navigationTitle(title)
            // The divider under the bar, as a Mac window's title bar has it:
            // none at the page's top, drawn once content scrolls under
            // (the page reports its edge; the shell cannot see inside a
            // web view).
            #if os(iOS)
            .toolbarBackgroundVisibility(screen.atTop ? .hidden : .visible, for: .navigationBar)
            #else
            // A Mac window's bar always has its faint line under it, the
            // one that separates the title bar from everything else, as
            // the sidebar's does from the content.
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            #endif
            #if os(iOS)
            // No navigationSubtitle here: the principal item below draws
            // the line in the app's face, and the bar drew its own on top
            // of it (two "Not set up"s, one over the other, 2026-10-21).
            .navigationBarTitleDisplayMode(.inline)
            // A wide window's title is the leading item above, in the app's
            // face; the bar drew its own in the middle too (an iPad's bar had
            // the name twice, 2026-12-12).
            .toolbar(removing: titleLeads ? .title : nil)
.toolbar(barShown ? .visible : .hidden, for: .navigationBar)
            #else
            .toolbar(barShown ? .visible : .hidden, for: .windowToolbar)
            #endif
            #if os(macOS)
            // A Mac window has ONE toolbar, and every lane's NavigationStack
            // is alive in it. A stack with a push puts its own back button
            // there under one fixed name, so a second lane with a push asked
            // for that name again and AppKit killed the app (1.0 (101),
            // 2026-11-18: a page pushed in Tools while one was pushed in
            // Workspaces). The stack's own ‹ is hidden; ours is drawn below,
            // a new item per screen, and only by the lane in view.
            .navigationBarBackButtonHidden(pushed && !presented)
            #endif
            .toolbar {
                if active {
                    chromeItems
                }
            }
    }

    @ToolbarContentBuilder private var chromeItems: some ToolbarContent {
                #if os(macOS)
                // A pushed screen's ‹, in place of the stack's own (see
                // `body`): it pops what the stack would have, and ⌘[ is the
                // same move from the Navigate menu.
                if pushed, !presented {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            _ = model.dismissTop()
                        } label: {
                            Label("Back", systemImage: ShellIconMap.symbol(for: "back"))
                        }
                        .help("Back")
                    }
                }
                #endif
                // The sidebar's show/hide at the far leading edge, where the
                // HIG puts it: a tap clicks the page's own fold, which the
                // page hides under this one. Declared
                // before the title, which stands after it on a wide window.
                // A split has the platform's own, so the page's goes.
                if model.wideLayout, !model.splitShown, let fold = header?.sidebar {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            screen.activate(item: fold.id)
                        } label: {
                            Label(fold.label, systemImage: ShellIconMap.symbol(for: "sidebar"))
                        }
                        .help(fold.label)
                    }
                }
                // A root with a screen to its left wears the switcher's
                // button where ‹ would stand: neither ‹ nor ⋯, drawn as the thing you switch among and named
                // for the section.
                if !pushed, !presented, model.hasDrawer(screen) {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            model.openDrawer(for: screen)
                        } label: {
                            Label(model.drawerLabel(screen), systemImage: ShellIconMap.symbol(for: model.drawerIcon(screen)))
                                // The page's accent, as the items at the
                                // other end wear it: the bar leaves a
                                // leading item in the label's colour.
                                .foregroundStyle(.tint)
                        }
                        .help(model.drawerLabel(screen))
                    }
                } else if !pushed, model.pageBackInBar, let back = header?.back {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            screen.activate(item: back.id)
                        } label: {
                            Label(back.label, systemImage: ShellIconMap.symbol(for: "back"))
                        }
                    }
                }
                // The title drawn as an item of our own, on both platforms:
                // it is the one way the title and its line come out in the
                // app's face (ShellConfiguration.fontFamily), since the
                // bar's own title is set in the system's. On a Mac it is
                // also what makes the toolbar exist at all: a toolbar with
                // no items is not made, and then a window with its title
                // bar hidden has nothing to drag by.
                ToolbarItem(placement: titlePlacement) { titleControl }
                // A Mac's toolbar wraps each item in a glass capsule; a title
                // is not a button and wears none (2026-10-22).
                .sharedBackgroundVisibility(.hidden)
                #if os(macOS)
                // With nothing in the middle a Mac's bar stands the page's
                // items right after the title: the middle is held, so they
                // go to the trailing edge, where a window's actions are.
                if titleLeads, !presented, model.sectionTabs.count <= 1 {
                    ToolbarItem(placement: .principal) {
                        Color.clear.frame(width: 1, height: 1)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                #endif
                // One toolbar on a wide window: the
                // web's masthead hides under this one, which carries what the
                // masthead did, natively. Its middle is the section switch,
                // Workspaces | Tools, the platform's own segmented control; the wordmark is not carried.
                // Each section is its picture and its word, as the masthead
                // draws them, in the platform's own
                // segmented control, the lit one the section in view. A
                // group of bordered toggles was tried first and was not
                // glass.
                if model.wideLayout, !presented, model.sectionTabs.count > 1 {
                    ToolbarItem(placement: .principal) {
                        #if os(macOS)
                        // AppKit's own segmented control: SwiftUI's draws a
                        // segment's picture OR its words on a Mac, never both.
                        // A click on the section already lit opens that
                        // section's own list (the workspaces, the Tools
                        // overview): what the web's masthead tab does, and
                        // what a phone's re-tapped tab does. A segmented control's own convention
                        // is a no-op there; this is the one way from inside
                        // a workspace back to the list without the rail.
                        SectionSwitch(tabs: model.sectionTabs, active: model.activeSection) { id in
                            model.activateTab(id, page: id == model.activeSection)
                        }
                        #else
                        Picker("Section", selection: Binding(
                            get: { model.activeSection ?? "" },
                            set: { id in if id != model.activeSection, !id.isEmpty { model.activateTab(id) } }
                        )) {
                            ForEach(model.sectionTabs) { tab in
                                // The section's word, plural, as the masthead
                                // had it; the tab's own is the phone's place.
                                Label(tab.section ?? tab.label, systemImage: ShellIconMap.symbol(for: tab.icon ?? "circle"))
                                    .tag(tab.id)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        #endif
                    }
                }
                // You, at the trailing edge, on every screen of a wide
                // window: the email, opening the switcher as the web's
                // corner does.
                if model.wideLayout, !presented, !model.accountDetail.isEmpty,
                   let you = model.accountTab {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            model.activateTab(you.id, page: true)
                        } label: {
                            Label(model.accountDetail, systemImage: ShellIconMap.symbol(for: "account"))
                                .labelStyle(.titleAndIcon)
                                .font(itemFont)
                                // Room either side of the picture and the
                                // email: the capsule hugged them.
                                .padding(.horizontal, 8)
                        }
                        .help("Accounts")
                    }
                }
                // A presented screen always has a way out: ✕, and Escape,
                // unless the page declares its own close. A Mac page has no
                // phone header to take ✕ from, and a Mac sheet has no swipe,
                // so the store's sheet could not be closed at all.
                // On a Mac the sheet draws its own ✕ (`PresentedClose`); a
                // toolbar close there stood as a second one, at the sheet's
                // foot.
                #if os(iOS)
                if presented, !(header?.trailing ?? []).contains(where: { $0.id == "close" || $0.icon == "close" }) {
                    ToolbarItem(placement: closePlacement) {
                        Button {
                            _ = model.dismissTop()
                        } label: {
                            Label("Close", systemImage: ShellIconMap.symbol(for: "close"))
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                }
                #endif
                // The trailing column's show/hide (an inspector, a detail
                // column), at the far trailing edge of a wide window: a tap
                // clicks the page's own fold, as the sidebar's does.
                // Where the column is a pane of the split, the button opens
                // and closes the split's (`InspectorPane`), not the page's.
                if model.wideLayout, !presented, let fold = header?.inspector {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            if model.hasInspectorPane(screen) { model.showInspector(!model.inspectorPresented) }
                            else { screen.activate(item: fold.id) }
                        } label: {
                            Label(fold.label, systemImage: ShellIconMap.symbol(for: "inspector"))
                        }
                        .help(fold.label)
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    // One role the bar stands in for: `account`, when the
                    // bar has an Account tab (the app's way to the
                    // switcher; the web keeps you top right). The `menu`
                    // role is a tap like any other: ⋯ opens the web's own
                    // menu page, with everything on it.
                    // Every window draws every item the page declares: the
                    // page draws none of its own in the app. One that says
                    // `data-shell-toolbar="only"` is a wide window's alone.
                    ForEach((header?.trailing ?? []).filter { item in
                        (model.wideLayout || item.wideOnly != true) && !(item.id == "account" && model.barPresent)
                    }) { item in
                        Button {
                            screen.activate(item: item.id)
                        } label: {
                            if item.id == "account", !pushed {
                                // The switcher, worded, where the Mac's masthead
                                // showed the email.
                                Text(item.label).font(itemFont)
                            } else if item.id == "action", let icon = item.icon {
                                // The page's action is its picture alone, as Notes
                                // and Mail draw theirs; its words are its
                                // accessible name and, on a Mac, its tooltip.
                                Image(systemName: ShellIconMap.symbol(for: icon))
                                    .accessibilityLabel(item.label)
                                    .help(item.label)
                            } else if let icon = item.icon {
                                Label(item.label, systemImage: ShellIconMap.symbol(for: icon))
                            } else {
                                Text(item.label).font(itemFont)
                            }
                        }
                    }
                }
    }
}

/// A popover under the bar's title: the page alone, no bar of its own,
/// as wide as a sidebar and as tall as its page, up to most of the window.
struct TitlePopover: View {
    @ObservedObject var screen: ShellScreen
    let model: ShellStackModel
    @Environment(\.shellContainerSize) private var container
    /// The size it had when its page was hidden: a landing's height must
    /// not resize a popover that is closing on it.
    @State private var held: CGSize?

    static func size(content: Double?, container: CGSize) -> CGSize {
        let width = min(360, max(container.width - 24, 240))
        let cap = max(container.height * 0.6, 200)
        let height = min(max(CGFloat(content ?? Double(cap)), 120), cap)
        return CGSize(width: width, height: height)
    }

    var body: some View {
        let concealed = model.conceals(screen)
        let fresh = Self.size(content: screen.state?.height, container: container)
        let size = concealed ? (held ?? fresh) : fresh
        ShellScreenView(screen: screen, fallbackColor: model.themeColor)
            // Hidden while a page that may be the landing is on its way,
            // and while it closes on one (`conceals`): the landing never
            // paints in here.
            .opacity(concealed ? 0 : 1)
            .overlay { SlowLoad(waiting: concealed && screen.loadFailure == nil) }
            .frame(width: size.width, height: size.height)
            .onChange(of: concealed, initial: true) { _, now in held = now ? (held ?? fresh) : nil }
            .presentationCompactAdaptation(.popover)
    }
}

/// The title's menu: one section per group, a checkmark on the page in
/// view, each item its picture, its words and its line. A choice clicks
/// the page's own link, so the link's `data-shell` says how it opens.
struct TitleMenu: View {
    let groups: [ShellMenuGroup]
    let screen: ShellScreen

    var body: some View {
        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
            Section {
                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                    #if os(iOS)
                    // A button, whose second text an iOS menu draws as the
                    // row's second line (a toggle's it drops); the page in
                    // view wears the checkmark in the picture's place.
                    Button {
                        if !item.current { screen.activate(menuItem: item.href) }
                    } label: {
                        Text(item.label)
                        if let detail = item.detail, !detail.isEmpty { Text(detail) }
                        if item.current {
                            Image(systemName: "checkmark")
                        } else if let icon = item.icon {
                            Image(systemName: ShellIconMap.symbol(for: icon))
                        }
                    }
                    #else
                    Toggle(isOn: Binding(
                        get: { item.current },
                        set: { _ in if !item.current { screen.activate(menuItem: item.href) } }
                    )) {
                        Label {
                            Text(item.label)
                            if let detail = item.detail, !detail.isEmpty { Text(detail) }
                        } icon: {
                            if let icon = item.icon { Image(systemName: ShellIconMap.symbol(for: icon)) }
                        }
                    }
                    #endif
                }
            } header: {
                if let label = group.label, !label.isEmpty { Text(label) }
            }
        }
    }
}

#if os(macOS)
/// The Mac toolbar's section switch, Workspaces | Tools: AppKit's segmented
/// control, which is the glass segmented control of a Tahoe toolbar and
/// draws each segment's picture beside its words. SwiftUI's segmented picker draws one or the other on a Mac,
/// and a group of bordered toggles was not glass.
struct SectionSwitch: NSViewRepresentable {
    var tabs: [ShellTab]
    var active: String?
    var select: (String) -> Void

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentStyle = .automatic
        control.trackingMode = .selectOne
        control.controlSize = .regular
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.ids = tabs.map(\.id)
        context.coordinator.select = select
        if control.segmentCount != tabs.count { control.segmentCount = tabs.count }
        let font = control.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize(for: control.controlSize))
        for (i, tab) in tabs.enumerated() {
            let word = tab.section ?? tab.label
            control.setLabel(word, forSegment: i)
            let image = NSImage(systemSymbolName: ShellIconMap.symbol(for: tab.icon ?? "circle"), accessibilityDescription: word)
            control.setImage(image, forSegment: i)
            control.setImageScaling(.scaleProportionallyDown, forSegment: i)
            control.setToolTip(word, forSegment: i)
            // Room around each segment's picture and words: a segment sized
            // to fit sets them tight against the capsule. A width, not a control size,
            // so the glass keeps its height and its type.
            let words = (word as NSString).size(withAttributes: [.font: font]).width
            let picture = image?.size.width ?? 16
            control.setWidth(ceil(words + picture + 6 + 2 * 14), forSegment: i)
        }
        control.selectedSegment = tabs.firstIndex(where: { $0.id == active }) ?? -1
        control.sizeToFit()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        var ids: [String] = []
        var select: (String) -> Void = { _ in }
        @objc func changed(_ control: NSSegmentedControl) {
            let i = control.selectedSegment
            if i >= 0, i < ids.count { select(ids[i]) }
        }
    }
}
#endif

/// A Mac sheet's ✕, drawn at the sheet's top trailing corner, in its bar: its NavigationStack materializes
/// no toolbar items at all (the app's own report counted none on the sheet
/// window, title included), so the toolbar's close never appeared and the
/// only way out was Escape. A page that declares its own close keeps it. On a phone the
/// toolbar's ✕ stands, and this draws nothing.
struct PresentedClose: ViewModifier {
    @ObservedObject var screen: ShellScreen
    let model: ShellStackModel
    @Environment(\.shellConfiguration) private var type

    private var declaresClose: Bool {
        (screen.state?.header?.trailing ?? []).contains(where: { $0.id == "close" || $0.icon == "close" })
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        content.overlay(alignment: .topTrailing) {
            if !declaresClose {
                Button {
                    _ = model.dismissTop()
                } label: {
                    Image(systemName: ShellIconMap.symbol(for: "close"))
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                .padding(.top, 9)
                .padding(.trailing, 12)
            }
        }
        #else
        content
        #endif
    }
}

/// The place's mark in the bar: a picture the page drew, a picture at a
/// URL, or a lettered badge in the page's colours, 22pt and rounded.
struct MarkView: View {
    let mark: ShellMark
    @Environment(\.shellConfiguration) private var type

    var body: some View {
        Group {
            if let data = mark.image, let image = platformImage(data) {
                image.resizable().scaledToFit()
            } else if let src = mark.src, let url = URL(string: src) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() } else { Color.clear }
                }
            } else if let text = mark.text {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color(mark.background) ?? Color.primary)
                    Text(text)
                        .font(type.font(size: 11, weight: .semibold, relativeTo: .caption))
                        .foregroundStyle(color(mark.foreground) ?? Color.white)
                }
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityHidden(true)
    }

    private func platformImage(_ data: Data) -> Image? {
        #if os(iOS)
        return UIImage(data: data).map(Image.init(uiImage:))
        #else
        // Sized here as well as framed: where a narrow window's toolbar puts
        // the title in its » menu, AppKit draws the image at its own size and
        // the frame means nothing; the mark filled the menu.
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = 22 / max(image.size.width, image.size.height)
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return Image(nsImage: image)
        #endif
    }

    /// `#rrggbb`, `rgb(…)` or `rgba(…)`, as a canvas normalises the page's colour.
    private func color(_ css: String?) -> Color? {
        guard let css else { return nil }
        if css.hasPrefix("#"), css.count == 7, let v = UInt32(css.dropFirst(), radix: 16) {
            return Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
        }
        guard let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")") else { return nil }
        let parts = css[css.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        let a = parts.count > 3 ? parts[3] : 1
        if a == 0 { return nil }
        return Color(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255).opacity(a)
    }
}

/// One screen: its web view over its theme background. Deliberately
/// chrome-less — the tab bar is CONTAINER chrome (ShellStack renders one
/// stationary bar above the whole stack); compose GlassTabBar yourself in
/// custom arrangements.
public struct ShellScreenView: View {
    @ObservedObject var screen: ShellScreen
    /// Painted until this screen's own document reports a theme — a pushed
    /// screen inherits the presenting screen's color so transitions never
    /// flash a foreign background.
    var fallbackColor: Color?
    /// The page runs to the top of its column, under the bar (a split's
    /// sidebar and inspector, as the platform's own columns do).
    var toTop: Bool = false
    /// The page runs under a toolbar that is still drawn (a split's
    /// columns): it is told the bar's height.
    var underBar: Bool = false
    /// Nothing painted behind the page: a split's sidebar, whose page is
    /// clear so the platform's sidebar material shows through it.
    var clear: Bool = false

    public init(screen: ShellScreen, fallbackColor: Color? = nil, toTop: Bool = false, underBar: Bool = false, clear: Bool = false) {
        self.screen = screen
        self.fallbackColor = fallbackColor
        self.toTop = toTop
        self.underBar = underBar
        self.clear = clear
    }

    /// DEBUG origin hint for the offline card — the app injects it so the
    /// package stays app-agnostic.
    public static var offlineOriginHint: String?

    /// The height of the bar this page runs under, as measured.
    @State private var barInset: CGFloat = 0

    public var body: some View {
        ShellWebView(screen: screen)
            .overlay {
                // A page asked for that has not drawn anything yet (a
                // screen just pushed or presented, on a slow link): never
                // only a blank (`SlowLoad`).
                SlowLoad(waiting: screen.requestedURL != nil && screen.state == nil && screen.loadFailure == nil)
                if screen.loadFailure != nil {
                    OfflineView(screen: screen, originHint: Self.offlineOriginHint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            (screen.state?.themeColor.flatMap(Color.cssHex)
                                ?? fallbackColor ?? Color.platformBackground)
                                .ignoresSafeArea()
                        )
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: screen.loadFailure)
            // Container inset only (home indicator, glass bar) — NOT the
            // keyboard region: the web view must END at the keyboard's top
            // edge so the page's h-dvh layout genuinely shrinks and the
            // composer rises with the transcript intact. Ignoring all
            // regions left a full-height page for WebKit to PAN when the
            // caret needed revealing — transcript shoved off-screen,
            // composer stranded mid-air (caught on a phone, twice).
            .ignoresSafeArea(.container, edges: toTop ? [.bottom, .top] : .bottom)
            #if os(macOS)
            .background { if underBar { NoTitlebarLine().frame(width: 0, height: 0) } }
            #endif
            // The bar the page runs under, measured: the page pads by this.
            .onGeometryChange(for: CGFloat.self) { proxy in
                underBar ? proxy.safeAreaInsets.top : 0
            } action: { inset in
                screen.setTopInset(inset)
                barInset = inset
            }
            #if os(macOS)
            // What scrolls up under the window's toolbar is hidden there,
            // rather than sitting over the window's buttons and the bar's items. The page already starts below the
            // bar (`--shell-inset-top`), so at rest nothing is hidden.
            // Why not the platform's own edge: WebKit (macOS 26/27) does set
            // `obscuredContentInsets` to the bar here by itself and adds
            // AppKit's scroll pocket, but the pocket stays inert for a web
            // view (its blur and hard edge hidden, at rest and scrolled), and
            // the only public way to style one is on titlebar and split
            // accessory controllers; WebKit's switches are private. Measured
            // 2026-12-16 in a bare window, a SwiftUI split, and this view.
            // When WebKit draws it, this mask goes.
            // The mask is laid out over the whole page, the bar's band too:
            // inside the safe area it began a bar lower and hid twice the
            // bar (0.38.7).
            .mask { UnderBarFade(inset: barInset).ignoresSafeArea() }
            #endif
        .background(
            (clear ? Color.clear : screen.canvasColor(fallback: fallbackColor))
                .ignoresSafeArea()
        )
    }
}

private extension ShellScreen {
    func canvasColor(fallback: Color?) -> Color {
        pageBackground ?? state?.themeColor.flatMap(Color.cssHex) ?? fallback ?? Color.platformBackground
    }
}

/// The mask of a page that runs under a Mac's toolbar: nothing at all
/// over the bar, the page in full below it. A fade inside the bar left
/// rows half-seen under the window's buttons (build 152); the bar's own
/// lower edge is the line they pass under, as a native sidebar's do.
struct UnderBarFade: View {
    var inset: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: max(inset, 0))
            Color.black
        }
    }
}

/// A sheet as tall as its page: the page says
/// `<meta name="shell:sheet" content="fit">` (or `data-shell-sheet="fit"`),
/// and the sheet stands at the page's reported height plus its own bar and
/// the room under the page, as a short menu's sheet does. Any other sheet,
/// and this one until its page has reported or when its page is taller than
/// the window allows, is the full sheet it always was.
enum SheetFit {
    /// The one value this build knows.
    static let fit = "fit"

    /// The sheet's height for its page, or nil for the full sheet: a page
    /// that does not ask, a value this build does not know, a page that
    /// has not said how tall it is, or one that would stand taller than
    /// `limit`, which scrolls in the full sheet. `chrome` is the sheet's
    /// own: its bar above the page and the room under it.
    static func height(sheet: String?, content: Double?, chrome: CGFloat, limit: CGFloat) -> CGFloat? {
        guard sheet?.trimmingCharacters(in: .whitespaces).lowercased() == fit,
              let content, content > 0 else { return nil }
        let height = (CGFloat(content) + max(chrome, 0)).rounded(.up)
        return height < limit ? height : nil
    }

    /// The tallest a sheet can stand in a window whose content, inside its
    /// safe area, is `container` tall: the full sheet on a phone, which
    /// leaves the status bar and the screen beneath showing above it.
    static func limit(container: CGFloat) -> CGFloat {
        #if os(iOS)
        container
        #else
        container - 40
        #endif
    }

    /// What stands around the page in a sheet: `top` is the inset above
    /// the page (the grabber and the sheet's bar), and `bottom` the room
    /// for the home indicator, the window's. Neither is the keyboard's, nor moves with the sheet:
    /// a sheet's bottom safe area grows with the keyboard and as the sheet
    /// slides away, and a page shrinks by the keyboard, so a height read
    /// from those followed them (a fit sheet stood 659pt tall while it
    /// closed, and changed four times while it opened over a keyboard).
    static func chrome(top: CGFloat, bottom: CGFloat) -> CGFloat {
        max(top, 0) + max(bottom, 0)
    }

    /// Where the page started in the last sheet shown: a sheet opened later
    /// starts at its page's height at once rather than full and then fitting.
    @MainActor static var lastTop: CGFloat?

    /// The height a sheet stands at, and when it may change. A sheet that
    /// is given a new height while it is still arriving, while the
    /// keyboard is coming or going, or while it leaves, is moved by UIKit
    /// in the middle of its own animation: over a keyboard, a phone's
    /// sheet stood the whole screen tall with the page at its top, and an
    /// empty sheet showed while the page was drawn above it. So the sheet
    /// opens at the height already known (the full sheet when none is),
    /// and takes the height its page asks for only once it stands still,
    /// once, and again only when the page's own height changes.
    struct Settle: Equatable {
        /// The sheet's height now; nil is the full sheet.
        private(set) var height: CGFloat?
        /// The height the page asks for now; nil is the full sheet.
        private(set) var target: CGFloat?
        /// Whether the sheet stands still: it has arrived, and no keyboard
        /// and no dismissal is moving it.
        private(set) var still = false

        /// A sheet opening, at the height its page has already asked for.
        init(opening target: CGFloat?) {
            height = target
            self.target = target
        }

        /// The page asks for a height. True when the sheet takes it now.
        @discardableResult
        mutating func ask(_ target: CGFloat?) -> Bool {
            self.target = target
            return apply()
        }

        /// The sheet stands still (it has arrived, the keyboard has done
        /// moving). True when it takes the height asked for meanwhile.
        @discardableResult
        mutating func stand() -> Bool {
            still = true
            return apply()
        }

        /// Something is moving the sheet (the keyboard, its dismissal):
        /// it keeps the height it has until it stands still again.
        mutating func move() { still = false }

        private mutating func apply() -> Bool {
            guard still else { return false }
            switch (height, target) {
            case (nil, nil): return false
            case let (now?, wanted?) where abs(now - wanted) < 2: return false
            default:
                height = target
                return true
            }
        }
    }

    /// How long a sheet takes to arrive, after which it may take its page's
    /// height; and how long the keyboard's last move is let settle.
    static let arrival: Duration = .milliseconds(550)
    static let calm: Duration = .milliseconds(150)

    /// The room under a sheet's page: the window's home indicator for a
    /// sheet at the bottom of the screen, none for a form in the middle of
    /// a wide window. Read from the window, which the keyboard never
    /// changes.
    @MainActor static func bottom(wide: Bool) -> CGFloat {
        #if os(iOS)
        guard !wide else { return 0 }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.safeAreaInsets.bottom ?? 0
        #else
        return 0
        #endif
    }

    /// A sheet's navigation stack, sized: detents and the drag indicator
    /// on iOS, the sheet window's frame on a Mac (`Settle` says when).
    struct Sheet<Page: View>: View {
        @ObservedObject var screen: ShellScreen
        let limit: CGFloat
        /// A form in the middle of a wide window, not a sheet at the bottom.
        let wide: Bool
        /// The sheet is going away: it keeps its height while it goes.
        let leaving: Bool
        @ViewBuilder let page: Page
        @State private var top: CGFloat? = SheetFit.lastTop
        @State private var settle: Settle
        @State private var arrived = false
        @State private var keyboardMoving = false

        init(screen: ShellScreen, limit: CGFloat, wide: Bool, leaving: Bool, @ViewBuilder page: () -> Page) {
            self.screen = screen
            self.limit = limit
            self.wide = wide
            self.leaving = leaving
            self.page = page()
            _settle = State(initialValue: Settle(opening: SheetFit.lastTop.flatMap {
                SheetFit.height(sheet: screen.state?.sheet, content: screen.state?.height,
                                chrome: SheetFit.chrome(top: $0, bottom: SheetFit.bottom(wide: wide)), limit: limit)
            }))
        }

        private var target: CGFloat? {
            top.flatMap {
                SheetFit.height(sheet: screen.state?.sheet, content: screen.state?.height,
                                chrome: SheetFit.chrome(top: $0, bottom: SheetFit.bottom(wide: wide)), limit: limit)
            }
        }

        var body: some View {
            NavigationStack {
                // What stands above the page: the inset of a view under it
                // that runs up under the bar, in the same layout pass as
                // the page, so the sheet's slide and the keyboard (which
                // only ever take room at the bottom) do not enter it.
                page.background {
                    Color.clear
                        .ignoresSafeArea(.container, edges: .top)
                        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top.rounded() } action: { now in
                            guard now > 0 else { return }
                            top = now
                            SheetFit.lastTop = now
                        }
                }
            }
            .onChange(of: target, initial: true) { _, wanted in settle.ask(wanted) }
            // Still once it has arrived and the keyboard is not moving, and
            // again each time the keyboard has done moving; never while it
            // leaves.
            .task {
                // Kept: SwiftUI has no signal for a sheet done arriving;
                // this bounds its slide in.
                try? await Task.sleep(for: SheetFit.arrival)
                guard !Task.isCancelled else { return }
                arrived = true
            }
            .task(id: [arrived, keyboardMoving]) {
                guard arrived, !keyboardMoving, !leaving else { return }
                // Kept: a debounce. The keyboard's did-change is the
                // signal; this lets a move that follows at once land
                // before the sheet stands.
                try? await Task.sleep(for: SheetFit.calm)
                guard !Task.isCancelled, !leaving else { return }
                settle.stand()
            }
            .onChange(of: leaving) { _, gone in if gone { settle.move() } }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { _ in
                settle.move()
                keyboardMoving = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { _ in
                keyboardMoving = false
            }
            #endif
            .sized(settle.height)
            .animation(.smooth(duration: 0.3), value: settle.height)
        }
    }
}

extension View {
    /// A sheet at `height`, or the full sheet when nil.
    @ViewBuilder fileprivate func sized(_ height: CGFloat?) -> some View {
        #if os(iOS)
        // An iPad's sheet in a wide window, a form in the middle, takes
        // the same height.
        self.presentationDetents(height.map { [.height($0)] } ?? [.large])
            .presentationDragIndicator(.visible)
        #else
        // Room for a flow's pages (the store's cards, the door): a
        // narrower sheet read cramped. A sheet that fits its page is as
        // tall as the page.
        self.frame(minWidth: 560, minHeight: height ?? 700, maxHeight: height ?? .infinity)
        #endif
    }
}

#if os(iOS)
/// The in-app browser for external links (ShellConfiguration.ExternalLinks
/// .inAppBrowser): Safari's cookie jar, Reader, share sheet — the user
/// never loses their place in the app.
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}
#endif

extension Color {
    /// The platform's neutral background, for when no theme is known yet.
    static var platformBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    /// Parses the CSS color shapes theme derivation produces: `#RGB` /
    /// `#RRGGBB` from metas, `rgb()` / `rgba()` from the bridge's pixel
    /// normalization. THE ONLY two shapes native accepts — anything else is
    /// the bridge's job to normalize (interfaces §5).
    public static func cssHex(_ css: String) -> Color? {
        guard let c = cssColorComponents(css) else { return nil }
        return Color(red: c.r, green: c.g, blue: c.b).opacity(c.a)
    }

    /// Testable core of the parser: 0-1 components, nil on anything but
    /// hex/rgb()/rgba().
    public static func cssColorComponents(
        _ css: String
    ) -> (r: Double, g: Double, b: Double, a: Double)? {
        let s = css.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("rgb") {
            let nums = s.drop(while: { $0 != "(" }).dropFirst().prefix(while: { $0 != ")" })
                .split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard nums.count >= 3 else { return nil }
            return (nums[0] / 255, nums[1] / 255, nums[2] / 255, nums.count >= 4 ? nums[3] : 1)
        }
        var hex = s
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let v = UInt64(hex, radix: 16) else { return nil }
        return (
            Double((v >> 16) & 0xFF) / 255,
            Double((v >> 8) & 0xFF) / 255,
            Double(v & 0xFF) / 255,
            1
        )
    }
}

