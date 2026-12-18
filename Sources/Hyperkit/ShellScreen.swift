import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// One screen = one WKWebView + its latest ShellState. Screens share a
/// process pool and the default website data store so cookies (session,
/// gate) span every screen (design doc §5).
@MainActor
public final class ShellScreen: NSObject, ObservableObject, Identifiable {
    public let id = UUID()
    public let webView: WKWebView
    // internal(set): a contract test stands a document up without a web view.
    @Published public internal(set) var state: ShellState?
    /// Set once native chrome for this screen is confirmed on screen; only
    /// then is the web chrome hidden (handshake, design doc §5).
    @Published public var acked = false

    /// Why this screen has nothing to show (design doc §8): the container
    /// owns connectivity knowledge — a webview whose origin is unreachable
    /// renders VOID, and a captive portal renders someone else's page.
    /// Cleared the moment a same-origin document commits.
    public enum LoadFailure: Equatable {
        /// No route to the origin — airplane mode, wrong network, LAN
        /// origin from the outside world.
        case unreachable
        /// The load is timing out — poor connectivity, half-working wifi.
        case timedOut
        /// The main frame landed on a FOREIGN host we never sent it to:
        /// the classic captive-portal hijack. Never render it as ours.
        case hijacked
        /// The server drew a line (`X-Shell-Minimum-Build`) and this app's
        /// build is below it: the page would not work, so the update
        /// card stands in for it (design doc, "Compatibility").
        case outdated
    }

    @Published public private(set) var loadFailure: LoadFailure?

    /// Where each file on its way down is being written.
    private var downloads: [ObjectIdentifier: URL] = [:]

    /// Something is on its way: a document (the shell sees it start and
    /// finish) or a round trip the page is waiting on (LiveView's
    /// page-loading events, from the script at the document's start). The
    /// shell draws nothing from it: it is what `drawn` waits out before a
    /// screen is shown. A dropped socket (page-loading reason "error") is
    /// loading too, and the page's own UI words the reconnect.
    @Published public private(set) var loading = false
    /// The page's socket dropped and is on its way back (LiveView's
    /// page-loading reason "error"). An app reads it to look for another
    /// way to its server when one stops answering (Loopyard does); the
    /// shell draws nothing from it.
    @Published public private(set) var reconnecting = false
    /// A new document is on its way and has not reported: from the main
    /// frame's provisional navigation until the bridge's first state. A
    /// sheet hides its web view meanwhile, so a flow's landing never paints
    /// inside it.
    @Published public private(set) var documentPending = false

    /// Waits until the page has drawn itself, or `limit` has passed: its
    /// document has reported and nothing is on its way (for a page with a
    /// loading lifecycle, its first connection is up), for a few frames
    /// running, so what it does as it connects (scrolling to its place) is
    /// done too.
    public func drawn(within limit: Duration) async {
        let clock = ContinuousClock()
        let end = clock.now + limit
        var quiet = 0
        // A page that has failed has its failure to show, now.
        while !Task.isCancelled, clock.now < end, quiet < 6, loadFailure == nil {
            quiet = settled ? quiet + 1 : 0
            // A frame's time, kept: what is waited on is `settled` holding
            // for six frames running, and no one signal says that; `limit`
            // bounds the whole wait.
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Whether the page stands as it will be read: its document has
    /// reported, its connection is quiet, and what a round trip changed has
    /// been reported too (`stateOwed`). Subresources can still be loading.
    var settled: Bool {
        state != nil && !documentPending && !pageLoading && !stateOwed && loadFailure == nil
    }

    /// A round trip has stopped and the page has not yet said what it
    /// declares now. A page's first connection redraws it (a header item
    /// the page as served had and the connected page has not), and the
    /// bridge reports again once it stops: until that report the bar would
    /// be drawn from the page as served, then change.
    private(set) var stateOwed = false

    /// Whether this screen's first page has drawn (`drawn`), or has failed
    /// and has its failure to show. A lane is not shown before its root
    /// has: until then the bar, the room it takes from the page and the
    /// split are still being made from what the page declares, and each
    /// was a frame of its own on screen. Once true it stays true: a page
    /// that loads another in its place is seen doing it, as before.
    @Published public private(set) var arrived = false
    private var arrival: Task<Void, Never>?

    /// Waits for the first page, once: for as long as nothing has come
    /// (there is nothing to show; a failure or a load given up ends the
    /// wait), then for the page to draw, no longer than
    /// `ShellStackModel.arrivalLimit`.
    private func awaitArrival() {
        loadEnded = false
        // Shown for its failure alone, and trying again: it has yet to
        // draw a first page.
        if arrived, state == nil, !committedSinceLoad { arrived = false }
        guard !arrived, arrival == nil else { return }
        arrival = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.committedSinceLoad, !self.loadEnded, self.loadFailure == nil {
                // A frame's time, kept: the screen is held only weakly
                // between looks, so one let go without `stop()` is freed;
                // a continuation woken by the three flags would hold it
                // until one changed. The load watchdog bounds the wait
                // (it sets `loadFailure`).
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled else { return }
            if let self, self.committedSinceLoad { await self.drawn(within: ShellStackModel.arrivalLimit) }
            guard !Task.isCancelled else { return }
            self?.arrived = true
            self?.arrival = nil
        }
    }
    /// The load asked for ended with no page: it failed, or was given up
    /// (a response the stack presented elsewhere, a policy's refusal).
    private var loadEnded = false
    /// The page has begun going to another page and has not reported it:
    /// a new document (as `documentPending`), or a LiveView navigation
    /// (page-loading `redirect`), whose new page is drawn before its state
    /// arrives. A popover whose flow lands hides its page meanwhile, so a
    /// landing never paints inside it.
    @Published public private(set) var navigating = false
    /// The page's own heading (its large title) is on screen: the bar's
    /// title stays blank until it scrolls away.
    @Published public private(set) var headingVisible = false
    /// Whether the page has said anything about its heading yet. Until it
    /// has, the bar holds its title: a title shown for a frame and then
    /// hidden under the heading was a flash on every load. The bridge speaks before the document's state, and
    /// says "none" for a page without a heading, so the wait is a tick.
    @Published public private(set) var headingKnown = false
    /// What that heading says: the bar's title steps aside only for its
    /// own words (Connectors over "Connectors"), not for a page's heading
    /// under a different title (Skills under the workspace's name).
    @Published public private(set) var headingText = ""
    /// The place's mark, as the page drew it beside its name: a picture,
    /// or a lettered badge's letter and colours.
    @Published public private(set) var mark: ShellMark?
    /// The page is at its top: the bar stands with no divider, as a Mac
    /// window's title bar does, until content scrolls under it.
    @Published public private(set) var atTop = true
    private var documentLoading = false { didSet { loading = documentLoading || pageLoading } }
    private var pageLoading = false {
        didSet {
            loading = documentLoading || pageLoading
            if !pageLoading { reconnecting = false }
        }
    }

    /// Retry the last intent (the offline screen's one button).
    public func retry() {
        loadFailure = nil
        if let url = requestedURL { load(url) } else { reload() }
    }

    /// A failure of the network, not of the place: the offline card says
    /// it, Retry mends it, and a saved place is kept.
    static func isNetworkFailure(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == "WebKitErrorDomain" { return true } // policy interruptions: ours
        return [NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed, NSURLErrorInternationalRoamingOff,
                NSURLErrorDataNotAllowed, NSURLErrorTimedOut, NSURLErrorCancelled].contains(e.code)
    }

    func classify(_ error: Error) {
        loadEnded = true
        reportTimedOut = false
        loadWatchdog?.cancel()
        documentLoading = false
        let code = (error as NSError).code
        switch code {
        case NSURLErrorNotConnectedToInternet,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorInternationalRoamingOff,
             NSURLErrorDataNotAllowed:
            loadFailure = .unreachable
        case NSURLErrorTimedOut:
            loadFailure = .timedOut
        case NSURLErrorCancelled:
            break // policy denials and our own interceptions, not failures
        case 102 where (error as NSError).domain == "WebKitErrorDomain":
            // WebKitErrorFrameLoadInterruptedByPolicyChange: a navigation
            // cancelled at the RESPONSE, which is ours when the stack
            // presents a sign-in page as a sheet instead of letting this
            // screen paint it (design doc §3 source 2). Not a failure.
            break
        default:
            // Unknown shapes still deserve a way out over a void.
            loadFailure = .unreachable
        }
    }

    /// THE event stream (interfaces doc §5): every message a screen emits,
    /// normalized. One subscriber — the orchestrator.
    public var onEvent: ((ShellScreen, ShellScreenEvent) -> Void)?
    /// Policy hook (interfaces doc §4): return false to take the navigation
    /// away from the web view — e.g. hand /auth/google to
    /// ASWebAuthenticationSession, or a cross-origin URL to the system
    /// browser. Nil = allow everything same-origin. (Separate from onEvent
    /// because it must ANSWER, synchronously.)
    public var navigationPolicy: ((URL) -> Bool)?

    /// The response's declared presentation (`X-Shell-Present`, design doc §3
    /// source 2), asked before the document is committed: true means the
    /// stack presents that URL elsewhere (a sheet over this screen) and
    /// this screen must NOT paint it. The only source that can speak for a
    /// redirect's destination before it is on screen: the meta (source 3)
    /// arrives after the paint, which flashed the sign-in page in the main
    /// window before it became a sheet.
    public var presentFromResponse: ((ShellPresentation, URL) -> Bool)?

    /// The app's answer to an HTTP authentication challenge from this
    /// screen's origin (`ShellConfiguration.authenticate`). Nil is
    /// WebKit's default handling.
    public var authenticate: (@MainActor (URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?))?

    /// The app's answer to whether this screen's origin's certificate is
    /// trusted (`ShellConfiguration.trustServer`). Nil is the system's.
    public var trustServer: (@MainActor (SecTrust, URL) -> Bool?)?

    /// Asks `authenticate` only for HTTP Basic or Digest on this screen's
    /// own origin (scheme, host and port), and `trustServer` only for the
    /// server trust of that origin over https; anything else, and
    /// everything when no hook is set, is WebKit's default handling.
    func answer(_ challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            guard let trustServer, let origin, origin.scheme?.lowercased() == "https",
                  space.protocol?.lowercased() == "https",
                  space.host.lowercased() == origin.host?.lowercased(),
                  space.port == (origin.port ?? 443),
                  let trust = space.serverTrust,
                  let trusted = trustServer(trust, origin)
            else { return (.performDefaultHandling, nil) }
            return trusted ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
        }
        guard let authenticate, let origin,
              [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod),
              let scheme = origin.scheme?.lowercased(), space.protocol?.lowercased() == scheme,
              space.host.lowercased() == origin.host?.lowercased(),
              space.port == (origin.port ?? (scheme == "https" ? 443 : 80))
        else { return (.performDefaultHandling, nil) }
        return await authenticate(challenge)
    }

    /// Takes WebKit's previous, next and done bar off the keyboard for this
    /// screen (`ShellConfiguration.formAccessoryBar`). The bar belongs to
    /// the view inside the web view that takes the keyboard, so that one
    /// view is given a subclass, made once, whose accessory is nothing. No
    /// other web view in the process is touched. Not iOS: nothing to do.
    public func removeFormAccessoryBar() {
        #if os(iOS)
        guard let content = webView.scrollView.subviews.first(where: { NSStringFromClass(type(of: $0)).hasPrefix("WKContent") }),
              let base = object_getClass(content) else { return }
        let name = NSStringFromClass(base) + "_ShellNoAccessory"
        var bare: AnyClass? = NSClassFromString(name)
        if bare == nil, let made = objc_allocateClassPair(base, name, 0) {
            let selector = #selector(getter: UIResponder.inputAccessoryView)
            let none: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
            if let original = class_getInstanceMethod(base, selector) {
                class_addMethod(made, selector, imp_implementationWithBlock(none), method_getTypeEncoding(original))
            }
            objc_registerClassPair(made)
            bare = made
        }
        if let bare { object_setClass(content, bare) }
        #endif
    }

    private let uiSink = UISink()

    /// The origin this screen trusts bridge messages from (S1: the script-
    /// message handler is reachable from EVERY frame, including cross-origin
    /// iframes embedded in our pages — messages from anywhere else are
    /// dropped before parsing).
    public let origin: URL?

    /// This app's build, compared against the line a server draws
    /// (`X-Shell-Minimum-Build`). Zero says nothing and is never outdated.
    public let build: Int
    /// Whether the app lets pages turn on a performance probe.
    let probesAllowed: Bool
    /// The probe running while the page asks for one (`ShellProbe`).
    private(set) var probe: ShellProbe?
    /// What the app adds to this screen's page (`ShellExtension`; docs/
    /// extensions.md), by its `kind`: each one the app can offer.
    private(set) var extensions: [String: any ShellExtension] = [:]

    /// One of this screen's extensions, by its type.
    public func `extension`<E: ShellExtension>(_ type: E.Type) -> E? { extensions[E.kind] as? E }

    /// Speech to text for the page (protocol: "Dictation"), where the app
    /// can use the microphone.
    var dictation: ShellDictation? { `extension`(ShellDictation.self) }

    /// A screen made ahead of being shown: a link's finger-down head start,
    /// a held link's preview, a warm destination waiting off screen. Its
    /// page loads and draws, but what it says to the app's extensions
    /// waits until it is shown: a page loaded ahead of time must not take
    /// what belongs to the page in front. (A finger on an agent in a phone's
    /// drawer loaded a hidden copy of that agent's page, whose message box
    /// took the dictation running: the words went to a page nobody saw, and
    /// the one shown never lit.) Shown, what it said is handed over in
    /// order, and its extensions are told it is in view.
    public internal(set) var offstage = false {
        didSet {
            guard oldValue, !offstage else { return }
            let waiting = heldForExtensions
            heldForExtensions = []
            for message in waiting { receive(message) }
            extensionsShown()
        }
    }
    /// What the page said to an extension while offstage, oldest first.
    private var heldForExtensions: [[String: Any]] = []

    public init(
        userAgentSuffix: String = "Hyperkit/0",
        build: Int = 0,
        queries: [String: ShellQuery] = ShellQuery.defaults,
        origin: URL? = nil,
        probes: Bool = true,
        extensions: [any ShellExtension.Type]? = nil
    ) {
        self.origin = origin
        self.build = build
        self.probesAllowed = probes
        let config = WKWebViewConfiguration()
        // Cookie/session sharing comes from the shared default data store;
        // WKProcessPool has been an inert deprecation since iOS 15.
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = userAgentSuffix
        let controller = WKUserContentController()
        // The shell's mark on the document, before anything paints (main
        // doc §5, "Native detection"): the shell draws every piece of
        // chrome a page declares, so the page's own copy is hidden from
        // its first frame. It used to wait for the handshake ack, one
        // round trip after the document ended, and every full load (the
        // hub's Workspaces | Tools, two live sessions) flashed the web
        // header under the native bar for that round trip. The ack
        // still hands the page the chrome's geometry (§7).
        controller.addUserScript(WKUserScript(
            source: Self.widthRule(for: .current) + Self.markScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: ShellBridge.source(queries: queries),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let offered = extensions ?? ShellExtensions.available()
        for type in offered {
            // At the document's start: a page's own scripts find the
            // extension's object (`window.shellDictation`) already there,
            // and can offer it at once.
            controller.addUserScript(WKUserScript(
                source: type.script,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        if probes {
            controller.addUserScript(WKUserScript(
                source: ShellProbe.script,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            ))
        }
        config.userContentController = controller

        webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = uiSink
        // The container paints the page's theme color (ShellScreenView); a
        // transparent web view lets it show through before first paint, so
        // pushes never flash white (caught on camera in loop v8).
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #else
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        super.init()
        uiSink.owner = self
        controller.add(ScriptSink(owner: self), name: ShellBridge.messageHandlerName)
        webView.navigationDelegate = self
        // WebKit's OWN history swipe stays off: the shell's stack is the
        // way back, and a screen reached inline has the page's ‹ in the
        // bar. With it on, a swipe slid the page over WebKit's stale
        // snapshot of the one before (rendered before dark mode fell), went back
        // while a slow link was still loading and then landed on it
        // anyway, and after an account switch walked into the old
        // account's pages. The native pop of a pushed
        // screen is untouched.
        webView.allowsBackForwardNavigationGestures = false
        for type in offered { self.extensions[type.kind] = type.init(page: webView) }
        // A link held down previews where it goes, in a screen of the
        // stack's own (`UISink`, `peek`). WebKit's own preview is never
        // shown: it renders in a web view that shares this configuration,
        // bridge and all, and would speak as this screen. The bridge keeps
        // every link that does not say how it opens from being held.
        webView.allowsLinkPreview = true
    }

    /// The last URL this screen was ASKED to load. `webView.url` lags until
    /// the navigation commits (nil for a screen mid-birth), and `state` only
    /// exists after the bridge reports — this is the intent, available
    /// synchronously. The under-synthesis skip check reads it.
    public private(set) var requestedURL: URL?

    private var processDeaths: [Date] = []

    /// Loading a place it was not just sent to (a cold start's saved
    /// place, a reload after its process died): until a document commits,
    /// an HTTP error answer or a failure that is not the network's goes to
    /// `restoreFailed`, which may take it so no error page is shown.
    public internal(set) var restoring = false
    /// Asked when a restore did not get a page, with the URL that failed.
    /// True: the stack took it, and the response is not shown.
    var restoreFailed: ((ShellScreen, URL?) -> Bool)?

    /// Loads a saved place (see `restoring`).
    public func restore(_ url: URL) {
        load(url)
        restoring = true
    }

    public func load(_ url: URL) {
        restoring = false
        requestedURL = url
        webView.load(URLRequest(url: url))
        armLoadWatchdog()
        awaitArrival()
    }

    /// Loads a request the app built itself (the sign-in exchange, a POST
    /// carrying a credential in its body). The intent kept for Retry and
    /// "Open in Browser" is the origin, never the request: neither may
    /// replay a credential.
    public func load(_ request: URLRequest) {
        requestedURL = origin
        webView.load(request)
        armLoadWatchdog()
        awaitArrival()
    }

    /// An unroutable origin HANGS — TCP keeps trying for 60+ seconds
    /// before iOS reports anything, and the screen is void the whole
    /// time (a LAN dev origin from outside the building; caught blank on
    /// a phone AND blank again in the sim repro). If nothing commits
    /// within the grace window, say so proactively; the load keeps
    /// trying underneath, a late commit clears the card, and a real
    /// error upgrades the message.
    private var loadWatchdog: Task<Void, Never>?
    private var committedSinceLoad = false
    var firstReportLimit: Duration = .seconds(8)
    private var reportTimedOut = false

    // Commit only means WebKit accepted a document. A fresh screen still
    // needs a bridge report before the host can show it.
    private func awaitFirstReport() {
        loadWatchdog?.cancel()
        reportTimedOut = false
        guard state == nil, loadFailure == nil else { return }
        let limit = firstReportLimit
        loadWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, self.state == nil, self.loadFailure == nil else { return }
            self.reportTimedOut = true
            self.loadFailure = .timedOut
        }
    }

    private func armLoadWatchdog(seconds: Double = 8) {
        committedSinceLoad = false
        reportTimedOut = false
        loadWatchdog?.cancel()
        loadWatchdog = Task { @MainActor [weak self] in
            // The grace window itself: nothing to wait on but time.
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled,
                  !self.committedSinceLoad, self.loadFailure == nil
            else { return }
            self.loadFailure = .timedOut
        }
    }

    public func reload() {
        webView.reload()
    }

    #if os(iOS)
    /// Attach the web view to the key window — invisible, behind everything,
    /// inert — so WebKit treats it as displayable and RENDERS while the push
    /// animation runs. A detached web view defers first paint until it joins
    /// a window, which reads as "slide over, THEN the page loads."
    /// SwiftUI's representable re-parents the view when the destination
    /// appears; `ShellWebView.makeUIView` undoes the invisibility.
    /// `like` is the screen whose place this one will take: the page is
    /// laid out in that screen's frame, so it does not change shape (and
    /// move what it scrolled to) when it is shown.
    public func warmAttach(like other: ShellScreen? = nil) {
        guard webView.superview == nil,
              let window = UIApplication.shared.connectedScenes
                  .compactMap({ $0 as? UIWindowScene })
                  .flatMap(\.windows)
                  .first(where: \.isKeyWindow)
        else { return }
        if let shown = other?.webView, shown.window === window, !shown.bounds.isEmpty {
            webView.frame = shown.convert(shown.bounds, to: window)
        } else {
            webView.frame = window.bounds
        }
        webView.alpha = 0.02
        webView.isUserInteractionEnabled = false
        window.insertSubview(webView, at: 0)
    }

    func adoptFromWarm() {
        webView.alpha = 1
        webView.isUserInteractionEnabled = true
    }
    #endif

    /// The page this screen shows: its document's URL once it has
    /// reported, else the one it was asked to load.
    var address: URL? { state.flatMap { URL(string: $0.url) } ?? requestedURL }

    /// The popover this screen's bar's title opened, drawn under the title.
    @Published public internal(set) var titlePopover: ShellScreen?

    /// Whether the last link the page followed was the bar's title's.
    public internal(set) var navigatedFromTitle = false

    /// The page asked for a new window (`target="_blank"`, `window.open`):
    /// it opens as a pushed screen, through the stack's one resolver, so
    /// another origin still goes outside and a sheet's flow loads it in
    /// place. A screen outside a stack loads it itself.
    func windowRequested(_ url: URL, newWindow: Bool = false) {
        if newWindow, openWindow?(url) == true { return }
        if let onEvent {
            onEvent(self, .navigate(url, .push, nil))
        } else {
            load(url)
        }
    }

    /// A link the page says opens as a screen, as it was last touched.
    struct PressedLink: Equatable {
        var url: URL
        var present: ShellPresentation
        var under: URL?
        /// A file the link stands for (`data-shell-share`): the held
        /// link's menu offers it to the system's share sheet.
        var share: URL?
    }

    /// The link under the finger (bridge `press`), should it be held.
    var pressed: PressedLink?

    /// A screen showing where a held link goes, made by the stack; nil
    /// when the link is not one the stack would simply load.
    var peek: ((PressedLink) -> ShellScreen?)?

    /// The preview went away: with the link when the person tapped it to
    /// open it, with nil when they let go.
    var peekEnded: ((ShellScreen, PressedLink?) -> Void)?

    /// The screen is done (`ShellStackModel.stop()`): nothing more loads,
    /// the page lets go of its connection, and no event leaves it.
    public func stop() {
        arrival?.cancel()
        loadWatchdog?.cancel()
        webView.stopLoading()
        setSuspended(true)
        onEvent = nil
        navigationPolicy = { _ in false }
        presentFromResponse = nil
    }

    /// Opens a same-origin URL in a new window of the app's
    /// (`ShellConfiguration.openWindow`); false when the app opens none or
    /// the URL is not one to load here.
    public var openWindow: ((URL) -> Bool)?

    /// Whether a navigation asks for a new window: Command held, or the
    /// middle button, as a browser reads a link click.
    static func asksForNewWindow(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType == .linkActivated else { return false }
        #if os(macOS)
        return action.modifierFlags.contains(.command) || action.buttonNumber == 2
        #else
        return action.modifierFlags.contains(.command)
        #endif
    }

    /// A message on the bus between panes, delivered to this one's page
    /// as a `shell:message` event.
    /// Only to a page of this origin, as it stands now: a pane that has
    /// gone somewhere else hears nothing.
    public func deliver(from: String, name: String, detail: Any?) {
        guard let origin, let at = webView.url, at.isSameOrigin(as: origin) else { return }
        let message: [String: Any] = ["from": from, "name": name, "detail": detail ?? NSNull()]
        guard JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message),
              data.count <= Self.busLimit,
              let json = String(data: data, encoding: .utf8)
        else { return }
        webView.evaluateJavaScript("window.__lvShellDeliver && window.__lvShellDeliver(\(json));")
    }

    /// The most a message on the bus may be, packed: the page's own limit
    /// on its files (32 MB) as base64, and room for the rest.
    static let busLimit = 48 * 1024 * 1024

    /// Go to a page in place, as a live link in it would (`__lvShellGo`):
    /// the main pane when its sidebar's row is picked.
    public func go(_ url: URL) {
        requestedURL = url
        webView.evaluateJavaScript("window.__lvShellGo(\(jsString(url.absoluteString)))")
    }

    /// Native tab tap → click the real anchor. Native never routes (design doc §2).
    public func activate(tab id: String) {
        webView.evaluateJavaScript("window.__lvShellActivate(\(jsString(id)))")
    }

    /// Native nav-bar item tap → click the header's own control (design doc
    /// §5). Same rule as the tabs: the page decides where it goes.
    public func activate(item id: String) {
        webView.evaluateJavaScript("window.__lvShellItem(\(jsString(id)))")
    }

    /// The bar's title tapped: click the title's own link. The link's own
    /// `data-shell` says how it opens.
    public func activateTitle() {
        webView.evaluateJavaScript("window.__lvShellTitle()")
    }

    /// An item chosen from the title's menu: click the menu's link with
    /// that href. Native never routes.
    public func activate(menuItem href: String) {
        webView.evaluateJavaScript("window.__lvShellMenu(\(jsString(href)))")
    }

    /// What marks a document as the shell's at its first byte. The CSS
    /// under `.shell-native` hides the page's own chrome and listens for
    /// the chrome inset.
    /// The mark that says native chrome stands in for the page's: a
    /// phone-shaped window only. A wide window keeps the web's own masthead
    /// and rails, as a browser does. Wide is one measure, the app's and the
    /// page's alike (`ShellStackModel.isWide`): a Mac's window always, an
    /// iPhone's never, and an iPad's from 768 points, the page's own
    /// breakpoint, read live, so an iPad split that narrows the window gets
    /// the bar and the mark together.
    static func widthRule(for device: ShellDevice) -> String {
        switch device {
        case .mac: return "window.__lvShellAlwaysWide = true;\n"
        case .phone: return "window.__lvShellNeverWide = true;\n"
        case .pad: return ""
        }
    }

    public static let markScript = #"""
    (function () {
      // Any window the app opens has the toolbar, which draws the page's
      // sidebar fold (shell-toolbar); only a phone-shaped one has the
      // bar and the native header (shell-native).
      // A Mac's window is never phone-shaped, however narrow it or a pane of
      // its split is: it has a toolbar, never a phone's bar. An iPhone's
      // always is, even turned on its side, wider than 767: the app keeps
      // its bar there. An iPad's follows the page's own width, the measure
      // the app's wide layout follows too (ShellStackModel.isWide). The
      // bridge reads the same answer (window.__lvShellCompact).
      var fixed = function (matches) { return { matches: matches, addEventListener: function () {} }; };
      var compact = window.__lvShellAlwaysWide === true ? fixed(false)
        : window.__lvShellNeverWide === true ? fixed(true)
        : window.matchMedia("(max-width: 767px)");
      window.__lvShellCompact = compact;
      function mark() {
        document.documentElement.classList.toggle("shell-native", compact.matches);
        document.documentElement.classList.add("shell-toolbar");
      }
      mark();
      if (compact.addEventListener) { compact.addEventListener("change", mark); }
      // A wide window draws a page's panes (data-shell-pane) natively, in
      // a split beside it: the page hides its own copy from the first frame.
      // On a Mac every window is wide, so it is there for good (toggled by
      // width, a window widened fast showed the page's own sidebar for a
      // frame before the change event added the class).
      function panes() { document.documentElement.classList.toggle("shell-panes", !compact.matches); }
      panes();
      if (compact.addEventListener) { compact.addEventListener("change", panes); }

      // The page's own loading lifecycle (LiveView's page-loading events:
      // its first connection, a live navigation, a form submit, a
      // reconnect), heard from the document's start. A page's deferred
      // scripts run before the document's end, where the bridge is added,
      // and begin its first connection there: listened for from the bridge,
      // that start went unheard, and a page still connecting read as drawn.
      // LiveView says why: "error" is a dropped socket on its way back,
      // which the page's own pill words; "redirect" is a page on its way.
      function say(message) {
        try { window.webkit.messageHandlers.shell.postMessage(message); } catch (e) {}
      }
      window.addEventListener("phx:page-loading-start", function (e) {
        say({ kind: "loading", on: true, reason: (e.detail && e.detail.kind) || null });
      });
      window.addEventListener("phx:page-loading-stop", function () {
        say({ kind: "loading", on: false });
      });

      // The bus between the panes of a window (client to client, never the
      // server): shellBus.post(to, name, detail) with to "main", "sidebar",
      // "inspector" or "*". It arrives as a "shell:message" event on the
      // other pane's window, detail {from, name, detail}. Files and blobs
      // anywhere in the detail travel too, as files again on arrival.
      // Files are read into memory and copied to each pane: a person's
      // drop, not gigabytes. Past the limit a post is refused.
      var busLimit = 32 * 1024 * 1024;
      function pack(v, budget) {
        budget = budget || { left: busLimit };
        if (typeof Blob !== "undefined" && v instanceof Blob) {
          budget.left -= v.size;
          if (budget.left < 0) { return Promise.reject(new RangeError("shellBus: files over " + busLimit + " bytes")); }
          return new Promise(function (done, fail) {
            var r = new FileReader();
            r.onload = function () {
              var url = String(r.result), comma = url.indexOf(",");
              done({ __shellFile: true, name: v.name || "", type: v.type || "", lastModified: v.lastModified || 0, data: url.slice(comma + 1) });
            };
            r.onerror = function () { fail(r.error); };
            r.readAsDataURL(v);
          });
        }
        if (typeof FileList !== "undefined" && v instanceof FileList) { v = Array.prototype.slice.call(v); }
        if (Array.isArray(v)) { return Promise.all(v.map(function (x) { return pack(x, budget); })); }
        if (v && typeof v === "object") {
          var keys = Object.keys(v);
          return Promise.all(keys.map(function (k) { return pack(v[k], budget); })).then(function (vals) {
            var o = {}; keys.forEach(function (k, i) { o[k] = vals[i]; }); return o;
          });
        }
        return Promise.resolve(v === undefined ? null : v);
      }
      function unpack(v, seen) {
        if (Array.isArray(v)) { return v.map(function (x) { return unpack(x, seen); }); }
        if (v && typeof v === "object") {
          if (v.__shellFile) {
            seen.files = true;
            var bin = atob(v.data), bytes = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) { bytes[i] = bin.charCodeAt(i); }
            return new File([bytes], v.name, { type: v.type, lastModified: v.lastModified || Date.now() });
          }
          var o = {}; Object.keys(v).forEach(function (k) { o[k] = unpack(v[k], seen); }); return o;
        }
        return v;
      }
      window.shellBus = {
        // The last message of each name, for a page whose listener came
        // after it (a sidebar told where the main pane is while it loaded).
        // A message that carried files is kept without them.
        last: Object.create(null),
        post: function (to, name, detail) {
          return pack(detail).then(function (d) {
            window.webkit.messageHandlers.shell.postMessage({ kind: "bus", to: String(to), name: String(name), detail: d });
          });
        }
      };
      window.__lvShellDeliver = function (m) {
        var seen = {};
        var message = { from: m.from, name: m.name, detail: unpack(m.detail, seen) };
        window.shellBus.last[m.name] = seen.files ? { from: m.from, name: m.name, detail: null } : message;
        window.dispatchEvent(new CustomEvent("shell:message", { detail: message }));
      };
    })();
    """#

    /// Handshake ack: native chrome is rendered — hand the page the
    /// chrome's geometry (design doc §7: the one fact that flows client →
    /// server; the web pads with the CSS var). The class is already on
    /// the document (`markScript`); adding it again is nothing.
    public func ackChrome() {
        guard !acked else { return }
        acked = true
        let mode = pane ?? (isDrawer ? "drawer" : nil)
        webView.evaluateJavaScript(mode.map { "window.__lvShellAck(\($0 == "drawer" ? "\"drawer\"" : jsString($0)));" } ?? "window.__lvShellAck();")
        setChromeInset(isDrawer || pane != nil ? 0 : chromeInset)
        sendTopInset()
    }

    /// The height of the toolbar a split's column runs under (its sidebar,
    /// its inspector); 0 for a page that ends under the bar. The page pads by `var(--shell-inset-top, 0px)`.
    public private(set) var topInset: CGFloat = 0

    public func setTopInset(_ inset: CGFloat) {
        guard inset != topInset else { return }
        topInset = inset
        sendTopInset()
    }

    private func sendTopInset() {
        webView.evaluateJavaScript(
            """
            document.documentElement.style.setProperty("--shell-inset-top", "\(Int(topInset))px");
            """
        )
    }

    /// The screen to the left of a section's root (the workspaces list
    /// beside a workspace, the switcher beside the account page): no
    /// native bar over it, so its page keeps its own header, and no glass
    /// bar under it.
    public var isDrawer = false
    /// The column of a wide window's split this screen is ("sidebar",
    /// "inspector"), nil for any other screen. Its page is told on the ack
    /// (`shell-pane`, `shell-pane-sidebar`).
    public var pane: String?

    /// A pane's page's own background, as WebKit sampled it.
    @Published public private(set) var pageBackground: Color?

    /// The container's current chrome inset (physical bottom edge → top of
    /// the glass bar; 0 while the keyboard has the bar's place). Owned and
    /// kept current by the stack model — the container MEASURES its chrome,
    /// it never assumes a number: a hard-coded 136 outlived the bar it was
    /// sized for (Lifecycle family, 2026-09-22).
    public var chromeInset: CGFloat = 0

    /// The chrome inset is LIVE geometry, not a constant: when the keyboard
    /// rises the glass bar leaves and the inset goes to 0, so the composer
    /// keeps one constant gap to whatever is beneath it — glass when idle,
    /// keyboard when typing. CSS transitions animate the change page-side;
    /// no page JS ever measures anything (custody: geometry is the
    /// container's, and this var is its one voice).
    public func setChromeInset(_ insetBottom: CGFloat) {
        let insetBottom = isDrawer ? 0 : insetBottom // no glass bar under the screen to the left
        webView.evaluateJavaScript(
            """
            document.documentElement.style.setProperty("--shell-inset-bottom", "\(Int(insetBottom))px");
            """
        )
    }

    /// Suspend/resume (design doc §5): a fully covered screen drops its
    /// LiveSocket; the document stays warm. Resume reconnects → LiveView
    /// rejoins → fresh render, so staleness is structurally impossible.
    public func setSuspended(_ suspended: Bool) {
        setSuspended(suspended, keepsDictation: false)
    }

    /// `keepsDictation`: the whole app is going to the background or coming
    /// back, not this screen in or out of view. Dictation is never ended by
    /// a screen going out of view: it follows the person to the next screen,
    /// whose page takes it (`ShellDictation.claim`). A screen coming back
    /// into view tells its page, which may take it.
    func setSuspended(_ suspended: Bool, keepsDictation: Bool) {
        if !suspended, !keepsDictation { extensionsShown() }
        let js = suspended
            ? "window.liveSocket && window.liveSocket.disconnect()"
            : "window.liveSocket && window.liveSocket.connect()"
        webView.evaluateJavaScript(js)
    }

    /// The page's screen is in view again: each extension is told.
    func extensionsShown() {
        for ext in extensions.values { ext.shown() }
    }

    /// Stops a dictation this screen's page started, keeping what it heard.
    public func endDictation() {
        guard let dictation else { return }
        Task { await dictation.stop(reason: "hidden") }
    }

    /// One bridge message, as the script sink hands it over (internal so
    /// the contract tests can feed one).
    func receive(_ body: Any) {
        guard let dict = body as? [String: Any] else { return }
        if let kind = dict["kind"] as? String, let ext = extensions[kind] {
            if offstage {
                // Kept for when it is shown; a page that never is says
                // little, and what is past a short queue is its noise.
                if heldForExtensions.count < 64 { heldForExtensions.append(dict) }
                return
            }
            ext.receive(dict)
            return
        }
        if dict["kind"] as? String == "navigate",
           let raw = dict["present"] as? String {
            // Unknown presentations degrade to inline = drop (design doc §9).
            guard let present = ShellPresentation(rawValue: raw) else { return }
            let url = (dict["href"] as? String).flatMap(URL.init(string:))
            // data-shell-under is a server path — resolve against the origin
            // (an absent or malformed value degrades to a plain push, §9).
            let under = (dict["under"] as? String).flatMap {
                URL(string: $0, relativeTo: origin)?.absoluteURL
            }
            navigatedFromTitle = (dict["anchor"] as? String) == "title"
            onEvent?(self, .navigate(url, present, under))
            return
        }
        if dict["kind"] as? String == "bus", let to = dict["to"] as? String, let name = dict["name"] as? String {
            onEvent?(self, .bus(to: to, name: name, detail: dict["detail"]))
            return
        }
        if dict["kind"] as? String == "feedback" {
            Self.feel(dict["style"] as? String)
            return
        }
        if dict["kind"] as? String == "preview" {
            #if os(macOS)
            if let local = Self.localPreview(dict, origin: origin) {
                if !ShellPreview.show([local], at: 0, shown: .init(picture: false,
                    localName: Self.fileName(dict["name"] as? String ?? "", type: nil),
                    localSize: dict["size"] as? Int64), from: webView) {
                    ShellPreview.releaseBlob(local, from: webView)
                }
                return
            }
            #endif
            let (files, at) = Self.previewFiles(dict, origin: origin)
            if !files.isEmpty {
                // One look at a time: a tap while one opens or is open
                // opens nothing more (`ShellPreview.current`).
                ShellPreview.show(files, at: at, frames: Self.previewFrames(dict), shown: Self.previewShown(dict),
                                  from: webView) { [weak self] challenge in
                    await self?.answer(challenge) ?? (.performDefaultHandling, nil)
                }
            }
            return
        }
        if dict["kind"] as? String == "press" {
            // The link under the finger, should it be held (`peek`).
            if let url = (dict["href"] as? String).flatMap(URL.init(string:)),
               let present = (dict["present"] as? String).flatMap(ShellPresentation.init(rawValue:)),
               [.push, .sheet, .popover].contains(present) {
                let under = (dict["under"] as? String).flatMap {
                    URL(string: $0, relativeTo: origin)?.absoluteURL
                }
                // Only a file of the app's own origin: it is fetched with the
                // page's session.
                let share = (dict["share"] as? String)
                    .flatMap { URL(string: $0, relativeTo: origin)?.absoluteURL }
                    .flatMap { url in origin.map { url.isSameOrigin(as: $0) } == true ? url : nil }
                pressed = PressedLink(url: url, present: present, under: under, share: share)
            } else {
                pressed = nil
            }
            return
        }
        if dict["kind"] as? String == "prewarm",
           let url = (dict["href"] as? String).flatMap(URL.init(string:)) {
            onEvent?(self, .prewarm(url))
            return
        }
        if dict["kind"] as? String == "heading", let visible = dict["visible"] as? Bool {
            let text = dict["text"] as? String ?? ""
            if headingText != text { headingText = text }
            if headingVisible != visible { headingVisible = visible }
            if !headingKnown { headingKnown = true }
            return
        }
        if dict["kind"] as? String == "mark" {
            let next = ShellMark(dict)
            if next != mark { mark = next }
            return
        }
        if dict["kind"] as? String == "edge", let top = dict["top"] as? Bool {
            if atTop != top { atTop = top }
            return
        }
        if dict["kind"] as? String == "scroll", let down = dict["down"] as? Bool {
            onEvent?(self, .scroll(down: down))
            return
        }
        if dict["kind"] as? String == "loading", let on = dict["on"] as? Bool {
            pageLoading = on
            // The bridge reports the page again once a round trip stops.
            if !on, state != nil { stateOwed = true }
            if on { reconnecting = (dict["reason"] as? String) == "error" }
            if on, (dict["reason"] as? String) == "redirect" { navigating = true }
            return
        }
        if dict["kind"] as? String == "action",
           let name = dict["name"] as? String {
            // The bridge sends the name alone (`push_event`'s `{name}`).
            onEvent?(self, .action(name, [:]))
            return
        }
        guard dict["kind"] as? String == "state",
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let state = try? JSONDecoder().decode(ShellState.self, from: data)
        else { return }
        let previousURL = self.state?.url
        // A live navigation: a look opening from the page it left is let go.
        if let previousURL, previousURL != state.url { ShellPreview.pageMoved(webView) }
        if documentPending { documentPending = false }
        if navigating { navigating = false }
        stateOwed = false
        if committedSinceLoad, self.state == nil {
            loadWatchdog?.cancel()
            if reportTimedOut, loadFailure == .timedOut { loadFailure = nil }
            reportTimedOut = false
        }
        // DOM edits can repeat the same declarations with every word.
        // Keep delivering reports and acknowledging documents below.
        if self.state != state { self.state = state }
        // A pane is painted behind with its own page's colour, as WebKit
        // reads it from the page: a column resized faster than the page
        // redraws shows that, not the window's or the main page's.
        if pane != nil {
            let background = Color(webView.underPageBackgroundColor)
            if pageBackground != background { pageBackground = background }
        }
        updateProbe(state)
        onEvent?(self, .state(state))
        // Ack per state delivery, not via SwiftUI onChange — two successive
        // documents can produce EQUAL states (assume-redirect back to the same
        // URL), and onChange won't fire on equality. `acked` resets in
        // didCommit, so this is exactly once per document.
        // Native chrome is the glass bar OR the nav bar (design doc §5): a
        // hub with no tabs still has a header for native to draw, and the
        // web header must hide for it. SwiftUI renders both from this same
        // state synchronously, so the ack holds its promise either way.
        // A pane of a split is always the shell's: its page is told so even
        // with no tabs or header of its own (the sidebar's list).
        if !state.tabs.isEmpty || state.header != nil || pane != nil { ackChrome() }
        // A document's own declaration never promotes it: how a page opens
        // is the link's word (or the server's, on the response); the
        // page's word only keeps a sheet already up. Redirect chains into sign-in say sheet on
        // the response, which is what presents them.
    }

    /// A page that names a path for reports gets a probe; one that stops
    /// naming it (or a document without it) stops it.
    func updateProbe(_ state: ShellState) {
        let wanted = probesAllowed && !(state.probe ?? "").isEmpty
        if wanted, probe == nil {
            probe = ShellProbe(webView: webView)
        } else if !wanted, let running = probe {
            running.stop()
            probe = nil
        }
    }

    private func jsString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(json.dropFirst().dropLast())
    }
}

extension ShellScreen: WKNavigationDelegate {
    /// The web process died — reload the URL, never white-screen
    /// (design doc §8; interfaces doc §6). A page that keeps killing it would
    /// reload forever, so a fourth death within a minute stops and shows
    /// the offline card, whose Retry starts over.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        processDeaths = processDeaths.filter { now.timeIntervalSince($0) < 60 } + [now]
        guard processDeaths.count <= 3 else {
            loadFailure = .unreachable
            return
        }
        // The page is reloaded from its address, which may be gone by now
        // (a long suspension): the same rules as a cold start's place.
        restoring = true
        webView.reload()
    }

    /// A new document committed: its bridge state is gone, so the
    /// handshake starts over and the chrome inset is handed to it again.
    /// The ack is per-DOCUMENT, never per-screen (a stale one left a
    /// document without its inset, caught on camera in the first demo
    /// run); the `shell-native` class needs no handshake, the user script
    /// puts it on every document at its start.
    public func webView(
        _ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!
    ) {
        mark = nil
        atTop = true
        // A new document: a look opening from the old one is let go.
        ShellPreview.pageMoved(webView)
        headingKnown = false // the new document speaks for its own heading
        headingVisible = false
        documentPending = true
        navigating = true
        documentLoading = true
        // A new document's page is not mid-round-trip; the old one's
        // events do not carry over.
        pageLoading = false
        stateOwed = false
    }

    public func webView(
        _ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await answer(challenge)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        documentLoading = false
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // A new document, at the same address or another: dictation goes
        // on. It follows the person, not the page (`ShellDictation`), and
        // the new page takes it up if it has somewhere to put the words
        // (`status()` says `listening`, and it claims it). Ending it here
        // stopped a session the person was still talking into on another
        // screen whenever the screen that started it loaded something else.
        restoring = false
        acked = false
        committedSinceLoad = true
        loadWatchdog?.cancel()
        // A committed document answers "why is this screen blank": ours →
        // all clear; a FOREIGN host we never navigated to → the captive-
        // portal hijack (never render someone else's page as the app's —
        // the person signs into the network in Safari, not in here).
        if let origin, let url = webView.url, !url.isSameOrigin(as: origin) {
            loadFailure = .hijacked
        } else {
            loadFailure = nil
            awaitFirstReport()
        }
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        documentPending = false
        navigating = false
        if restoring, !Self.isNetworkFailure(error), restoreFailed?(self, requestedURL) == true {
            restoring = false
            loadWatchdog?.cancel()
            documentLoading = false
            return
        }
        classify(error)
    }

    public func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
    ) {
        documentPending = false
        navigating = false
        classify(error)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url,
              navigationAction.targetFrame?.isMainFrame != false
        else { return decisionHandler(.allow) }
        // Command-click: the app's new window, when it opens one.
        if Self.asksForNewWindow(navigationAction), openWindow?(url) == true {
            return decisionHandler(.cancel)
        }
        // No policy set (a screen used outside a ShellStack): only our own
        // origin loads, never "anything, since nobody said no".
        let allowed = navigationPolicy?(url) ?? (origin.map { url.isSameOrigin(as: $0) } ?? false)
        // A link that says `download` is a file to keep, not a page: it is
        // fetched with the page's own session and handed to the system.
        if allowed, navigationAction.shouldPerformDownload { return decisionHandler(.download) }
        decisionHandler(allowed ? .allow : .cancel)
    }

    public func webView(
        _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    /// The system's tap for a press the page marked `data-shell-feedback`.
    static func feel(_ style: String?) {
        #if os(iOS)
        let strength: UIImpactFeedbackGenerator.FeedbackStyle =
            switch style { case "medium": .medium; case "heavy": .heavy; default: .light }
        UIImpactFeedbackGenerator(style: strength).impactOccurred()
        #else
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        #endif
    }

    #if os(macOS)
    // Only a blob created by our origin, never a file path or another network URL.
    static func localPreview(_ message: [String: Any], origin: URL?) -> URL? {
        guard let origin, let raw = message["local"] as? String, raw.hasPrefix("blob:"),
              let source = URL(string: String(raw.dropFirst(5))), source.isSameOrigin(as: origin),
              UUID(uuidString: source.lastPathComponent) != nil else { return nil }
        return URL(string: raw)
    }
    #endif

    /// The files a `preview` message names that are the app's own (they are
    /// fetched with the page's session), and where the one pressed stands
    /// among them. None when the one pressed is not the app's own.
    static func previewFiles(_ message: [String: Any], origin: URL?) -> ([URL], Int) {
        guard let origin, let named = message["files"] as? [String] else { return ([], 0) }
        let at = message["at"] as? Int ?? 0
        var files: [URL] = []
        var pressed: Int?
        for (index, raw) in named.enumerated() {
            guard let url = URL(string: raw), url.isSameOrigin(as: origin) else { continue }
            if index == at { pressed = files.count }
            files.append(url)
        }
        guard let pressed else { return ([], 0) }
        return (files, pressed)
    }

    /// Where each file a `preview` message names stands in the page, by its
    /// address: the viewer opens out of there and closes back into it.
    static func previewFrames(_ message: [String: Any]) -> [URL: CGRect] {
        guard let named = message["files"] as? [String],
              let frames = message["frames"] as? [[Double]] else { return [:] }
        var found: [URL: CGRect] = [:]
        for (raw, frame) in zip(named, frames) where frame.count == 4 && frame[2] > 0 && frame[3] > 0 {
            guard let url = URL(string: raw) else { continue }
            found[url] = CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
        }
        return found
    }

    /// What the page has of the file pressed (`ShellLook`): a picture's
    /// loaded bytes, their type and the address they came from.
    static func previewShown(_ message: [String: Any]) -> ShellPreview.Shown {
        ShellPreview.Shown(
            bytes: (message["bytes"] as? String).flatMap { Data(base64Encoded: $0) },
            type: message["type"] as? String,
            url: (message["shown"] as? String).flatMap(URL.init(string:)),
            picture: message["picture"] as? Bool ?? false)
    }

    /// Fetch a file of the app's own with the page's session and hand it to
    /// the system, as a link that says `download` does: a held link's
    /// Share (`data-shell-share`).
    func share(_ url: URL) {
        webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
            download.delegate = self
        }
    }

    /// Source 2 (design doc §3): the response names its presentation, and it
    /// is authoritative for a redirect's destination. Read here, before
    /// the document commits, so a page the stack will present as a sheet
    /// never paints in this screen first.
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        // Compatibility (design doc): the server says the oldest build it
        // still serves; below that line the page would not work, so the
        // update card stands in and the document never commits.
        if navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse,
           let minimum = response.value(forHTTPHeaderField: "X-Shell-Minimum-Build").flatMap(Int.init),
           ShellConfiguration.outdated(build: build, minimum: minimum) {
            loadWatchdog?.cancel()
            loadFailure = .outdated
            return decisionHandler(.cancel)
        }
        // A restored place that no longer answers (gone, forbidden, the
        // server failing): the stack drops it rather than show its error
        // page as the first thing the person sees.
        if restoring, navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse,
           response.statusCode >= 400,
           restoreFailed?(self, response.url ?? requestedURL) == true {
            restoring = false
            loadWatchdog?.cancel()
            return decisionHandler(.cancel)
        }
        guard navigationResponse.isForMainFrame,
              let response = navigationResponse.response as? HTTPURLResponse,
              let url = response.url,
              let raw = response.value(forHTTPHeaderField: "X-Shell-Present"),
              let present = ShellPresentation(rawValue: raw.lowercased()),
              presentFromResponse?(present, url) == true
        else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
    }
}

/// A file the page offered (`<a download>`): saved to a folder of its own in
/// the temporary directory, then handed to the system, which is where a
/// person says what becomes of it. On iOS that is the share sheet (Save
/// Image, Save to Files, AirDrop); on a Mac, a save panel.
extension ShellScreen: WKDownloadDelegate {
    public func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
    ) async -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-" + UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { return nil }
        let file = folder.appendingPathComponent(Self.fileName(suggestedFilename, type: response.mimeType))
        downloads[ObjectIdentifier(download)] = file
        return file
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        handOver(file)
    }

    /// A file from the origin is the origin's: its password and its
    /// certificate are answered as a page's are.
    public func download(
        _ download: WKDownload, respondTo challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await answer(challenge)
    }

    public func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// The name a file is kept under: the one the page gave, with no folders
    /// in it, and with the type's own ending when it has none (a picture
    /// named "chart" is "chart.png", so the system knows it for a picture).
    static func fileName(_ suggested: String, type: String?) -> String {
        var name = (suggested as NSString).lastPathComponent
        if name.isEmpty || name == "/" || name.hasPrefix(".") { name = "download" }
        if (name as NSString).pathExtension.isEmpty,
           let ending = type.flatMap({ UTType(mimeType: $0) })?.preferredFilenameExtension {
            name += "." + ending
        }
        return name
    }

    private func handOver(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        #if os(iOS)
        guard var top = webView.window?.rootViewController else { return }
        while let over = top.presentedViewController { top = over }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
        // An iPad shows it as a popover, which must say where it comes from.
        sheet.popoverPresentationController?.sourceView = webView
        sheet.popoverPresentationController?.sourceRect = CGRect(
            x: webView.bounds.midX, y: webView.bounds.maxY - 60, width: 1, height: 1)
        top.present(sheet, animated: true)
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.lastPathComponent
        panel.begin { answer in
            if answer == .OK, let to = panel.url {
                try? FileManager.default.removeItem(at: to)
                try? FileManager.default.moveItem(at: file, to: to)
            }
            try? FileManager.default.removeItem(at: folder)
        }
        #endif
    }
}

/// WKWebView silently IGNORES target="_blank" unless a UI delegate handles
/// the popup request (caught via the dev mailbox's injected target=_blank
/// claim links dead-tapping on the phone). A page that asks for a new
/// window gets a new screen: `windowRequested`.
private final class UISink: NSObject, WKUIDelegate {
    weak var owner: ShellScreen?

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            let newWindow = ShellScreen.asksForNewWindow(navigationAction)
            Task { @MainActor in owner?.windowRequested(url, newWindow: newWindow) }
        }
        return nil
    }

    /// A page's `alert()` and `confirm()` ask the UI delegate for a panel;
    /// with no answer WebKit shows nothing and answers "no", so a button
    /// that asks before it acts (a form's "Are you sure?") did nothing at
    /// all in an app. These are the system's own alert, on the page's
    /// window. Where none can be shown the answer is "no", at once: the
    /// handler is always called (WebKit aborts the app when one is dropped).
    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        UISink.ask(message, cancel: false, on: webView) { _ in completionHandler() }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        UISink.ask(message, cancel: true, on: webView, completionHandler)
    }

    @MainActor
    private static func ask(
        _ message: String,
        cancel: Bool,
        on webView: WKWebView,
        _ done: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        #if os(macOS)
        guard let window = webView.window else { return done(false) }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        if cancel { alert.addButton(withTitle: "Cancel") }
        alert.beginSheetModal(for: window) { response in
            done(response == .alertFirstButtonReturn)
        }
        #else
        // The screen in front: a sheet's when the page is in one.
        var front = webView.window?.rootViewController
        while let over = front?.presentedViewController, !over.isBeingDismissed { front = over }
        guard let front else { return done(false) }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if cancel {
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(false) })
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done(true) })
        front.present(alert, animated: true)
        #endif
    }

    #if os(macOS)
    /// A page's file input (`<input type=file>`) asks the UI delegate for a
    /// panel on macOS; with no answer WebKit does nothing, so a page's file
    /// button was dead in a Mac shell. This is the system's Open panel, on
    /// the window as a sheet. (iOS shows its own picker with no delegate.)
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        // WebKit aborts the whole app (an Objective-C exception, uncaught)
        // when this handler is let go without being called, and a sandboxed
        // app without the user-selected files entitlement gets no panel: it
        // never answers, the handler is dropped, and the app dies. Seen in
        // the Mac app on a press of the page's file button. Such an app
        // answers "nothing chosen" and says why, once, in the log.
        guard UISink.mayOpenFiles else {
            NSLog("Hyperkit: a page asked for a file, but this sandboxed app lacks com.apple.security.files.user-selected.read-only (or read-write); add it to the app's entitlements")
            completionHandler(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        let done: (NSApplication.ModalResponse) -> Void = { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
        if let window = webView.window {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }

    /// Whether this app may show an Open panel: not sandboxed, or sandboxed
    /// with access to files the person chooses.
    static let mayOpenFiles: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return true }
        func on(_ key: String) -> Bool {
            (SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool) == true
        }
        return !on("com.apple.security.app-sandbox")
            || on("com.apple.security.files.user-selected.read-only")
            || on("com.apple.security.files.user-selected.read-write")
    }()
    #endif

    #if os(iOS)
    /// The preview on screen and the link it is of.
    private var peeking: (screen: ShellScreen, link: ShellScreen.PressedLink)?
    private var opening = false
    /// What was picked from the held link's menu, done once the menu is gone.
    private var chosen: Chosen?
    private enum Chosen { case open, share(URL) }

    // A link held down. Only a link the page said opens as a screen gets
    // here (the bridge takes the callout off every other), and it shows
    // that screen small, with Open under it and Share for a link that
    // stands for a file. Anything else shows nothing.
    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        guard let owner, let link = owner.pressed, link.url == elementInfo.linkURL,
              let screen = owner.peek?(link)
        else {
            completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil, actionProvider: nil))
            return
        }
        peeking = (screen, link)
        opening = false
        chosen = nil
        // Under the preview: open it, as a tap on it does, and, for a link
        // that stands for a file, share that file. Each is done when the
        // menu has gone: a screen cannot be presented over one leaving.
        completionHandler(UIContextMenuConfiguration(
            identifier: nil,
            previewProvider: { PeekController(screen: screen) },
            actionProvider: { [weak self] _ in
                var actions = [
                    UIAction(title: "Open", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in
                        self?.chosen = .open
                    }
                ]
                if let file = link.share {
                    actions.append(
                        UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                            self?.chosen = .share(file)
                        }
                    )
                }
                return UIMenu(children: actions)
            }
        ))
    }

    // The preview was tapped: the link opens as it says, in that screen.
    func webView(
        _ webView: WKWebView,
        contextMenuForElement elementInfo: WKContextMenuElementInfo,
        willCommitWithAnimator animator: UIContextMenuInteractionCommitAnimating
    ) {
        guard let peeking else { return }
        opening = true
        animator.addCompletion { [weak self] in
            peeking.screen.webView.transform = .identity // drawn small in the preview
            self?.owner?.peekEnded?(peeking.screen, peeking.link)
            self?.peeking = nil
        }
    }

    func webView(_ webView: WKWebView, contextMenuDidEndForElement elementInfo: WKContextMenuElementInfo) {
        guard let peeking, !opening else { return }
        self.peeking = nil
        switch chosen {
        case .open:
            peeking.screen.webView.transform = .identity // drawn small in the preview
            owner?.peekEnded?(peeking.screen, peeking.link)
        case .share(let file):
            owner?.peekEnded?(peeking.screen, nil)
            owner?.share(file)
        case nil:
            owner?.peekEnded?(peeking.screen, nil)
        }
        chosen = nil
    }
    #endif
}

#if os(iOS)
/// What a held link shows: the screen it goes to, as the system sizes it.
private final class PeekController: UIViewController {
    let screen: ShellScreen

    init(screen: ShellScreen) {
        self.screen = screen
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let web = screen.webView
        // Seen, not touched: the tap that opens the preview is the
        // system's, and reached the page under the finger as a click of
        // its own. The screen takes touches again when it is shown
        // (`ShellWebView.makeUIView`).
        web.alpha = 1
        web.isUserInteractionEnabled = false
        web.removeFromSuperview()
        view.clipsToBounds = true
        view.addSubview(web)
    }

    // On a phone the preview is narrower than the screen the link opens
    // in. The page is laid out at that screen's width and drawn smaller,
    // so it does not change shape (and lose its place in a row scrolled
    // sideways) when the preview becomes the screen.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let web = screen.webView
        guard web.superview === view, view.bounds.width > 0 else { return }
        let full = view.window?.bounds.width ?? view.bounds.width
        let compact = view.window?.traitCollection.horizontalSizeClass == .compact
        let scale = compact && full > view.bounds.width ? view.bounds.width / full : 1
        web.transform = .identity
        web.bounds = CGRect(x: 0, y: 0, width: view.bounds.width / scale, height: view.bounds.height / scale)
        web.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        web.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
}
#endif

/// Breaks the WKUserContentController → handler retain cycle.
/// (ShellScreen rides NavigationStack paths via NSObject's identity-based
/// Hashable — no custom conformance needed or wanted.)
private final class ScriptSink: NSObject, WKScriptMessageHandler {
    weak var owner: ShellScreen?
    init(owner: ShellScreen) { self.owner = owner }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        // Trust boundary (design doc §8, S1): only the MAIN frame of the
        // trusted origin may speak shell. A cross-origin iframe can reach
        // window.webkit.messageHandlers too — its messages die here.
        guard message.frameInfo.isMainFrame else { return }
        let sender = message.frameInfo.securityOrigin
        Task { @MainActor in
            // No origin to compare against means no trust, not "trust all".
            guard let owner, let expected = owner.origin, sender.matches(expected) else { return }
            owner.receive(message.body)
        }
    }
}

/// SwiftUI wrapper for a screen's web view — per-platform representable.
#if os(iOS)
public struct ShellWebView: UIViewRepresentable {
    let screen: ShellScreen
    public init(screen: ShellScreen) { self.screen = screen }
    public func makeUIView(context: Context) -> ShellWebHost {
        screen.adoptFromWarm() // undo warm-attach invisibility; SwiftUI re-parents
        return ShellWebHost(screen.webView)
    }
    public func updateUIView(_ view: ShellWebHost, context: Context) {}
    /// The container's proposal is the size, full stop. Left to its default,
    /// SwiftUI consults the web view's own fitting size — and a view adopted
    /// from the warm-attach window reports a stale one: every warmed screen
    /// came out 488pt wide on a 440pt phone, clipping 24pt of gutter on each
    /// side while the never-warmed hub was right (measured 2026-09-22).
    /// Boundary family: a UIKit-side measurement crossed into SwiftUI layout
    /// un-normalized.
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: ShellWebHost, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// What SwiftUI lays out in a web view's place. SwiftUI gives a view it
/// has just taken no size at all for a moment before its real one, and a
/// page that had already drawn (a warm screen, a held link's preview) was
/// laid out at nothing in between: a row scrolled sideways lost its place
/// (measured 2026-12-06: its width went 402, 0, 402 and its scroll 2508,
/// 96, 96). The web view keeps the size it has until this has a real one.
public final class ShellWebHost: UIView {
    private let web: WKWebView

    init(_ web: WKWebView) {
        self.web = web
        super.init(frame: .zero)
        clipsToBounds = true // nothing shows until there is a size
        web.transform = .identity
        addSubview(web)
        Self.hosts.add(self)
    }

    /// Every host there is, so one that leaves can tell the others.
    private static let hosts = NSHashTable<ShellWebHost>.weakObjects()

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        reclaim()
        // Leaving with the web view in it: a host that is staying takes
        // it. A layout that changes shape around a screen (a root that
        // comes to stand in a split once its page has named a sidebar)
        // makes the new host while the old one is still in the window, so
        // the new one could not take the web view then, and nothing laid
        // it out again once the old one had gone: the column stayed empty.
        guard window == nil, web.superview === self else { return }
        for host in Self.hosts.allObjects where host !== self && host.web === web { host.reclaim() }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        reclaim()
        // Another host may have taken the web view since (a screen moves
        // between places); then it is that host's to size.
        guard web.superview === self, bounds.width > 0, bounds.height > 0 else { return }
        if web.frame != bounds { web.frame = bounds }
    }

    /// A host on screen takes its web view back from one that is not. The
    /// newest host takes the web view, and SwiftUI also makes hosts it never
    /// shows (a split's column put away, a layout being left): the one on
    /// screen was left empty, a white column whose page said it was hidden
    /// (an iPad's split after its right column was closed, 2026-12-12).
    /// A host in another window (the warm-attach one) keeps it.
    private func reclaim() {
        guard window != nil, web.superview !== self, web.superview?.window == nil else { return }
        addSubview(web)
        // At this host's size now, not a frame later at the last one's.
        if bounds.width > 0, bounds.height > 0, web.frame != bounds { web.frame = bounds }
        setNeedsLayout()
    }
}
#else
public struct ShellWebView: NSViewRepresentable {
    let screen: ShellScreen
    public init(screen: ShellScreen) { self.screen = screen }
    public func makeNSView(context: Context) -> WKWebView { screen.webView }
    public func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
