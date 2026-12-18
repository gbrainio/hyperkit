import SwiftUI
import Combine
import XCTest
import WebKit
import Network
@testable import Hyperkit

/// The bar's tabs, which make a root a place (a document with tabs).
let hubTabs: [[String: Any]] = [
    ["id": "workspaces", "label": "Workspaces", "href": "https://x.test/users/2/workspaces", "active": true],
    ["id": "tools", "label": "Tools", "href": "https://x.test/users/2/applications", "active": false]
]

/// Guardrails on the CONTRACT surfaces only — the parsers, wire generation,
/// and tolerance rules that are load-bearing and settled. Deliberately no
/// tests on orchestration (lanes, presentation flows): that layer is still
/// moving, and calcifying it would tax every iteration. Grow coverage
/// toward code as it earns stability.
final class ColorParsingTests: XCTestCase {
    func testSixDigitHex() {
        let c = Color.cssColorComponents("#F5F0E3")
        XCTAssertNotNil(c)
        XCTAssertEqual(c!.r, 245.0 / 255, accuracy: 0.001)
        XCTAssertEqual(c!.a, 1)
    }

    func testThreeDigitHexExpands() {
        let c = Color.cssColorComponents("#fff")
        XCTAssertEqual(c!.r, 1, accuracy: 0.001)
        XCTAssertEqual(c!.b, 1, accuracy: 0.001)
    }

    func testRgbFromPixelNormalizer() {
        // The exact shape the bridge's canvas readback produces.
        let c = Color.cssColorComponents("rgb(22, 16, 13)")
        XCTAssertEqual(c!.r, 22.0 / 255, accuracy: 0.001)
        XCTAssertEqual(c!.g, 16.0 / 255, accuracy: 0.001)
    }

    func testRgbaCarriesAlpha() {
        let c = Color.cssColorComponents("rgba(0, 0, 0, 0.5)")
        XCTAssertEqual(c!.a, 0.5, accuracy: 0.001)
    }

    func testAuthoredColorSpacesAreRejectedNotGuessed() {
        // oklch crossing the waist was the bug (caught on camera). Native
        // REFUSES anything but hex/rgb — normalization is the bridge's job.
        XCTAssertNil(Color.cssColorComponents("oklch(18% 0.012 55)"))
        XCTAssertNil(Color.cssColorComponents("color(display-p3 1 0 0)"))
        XCTAssertNil(Color.cssColorComponents("tomato"))
        XCTAssertNil(Color.cssColorComponents(""))
    }
}

final class BridgeGenerationTests: XCTestCase {
    func testQueriesAreBakedIn() {
        let src = ShellBridge.source(queries: ShellQuery.defaults)
        XCTAssertFalse(src.contains("__QUERIES__"), "placeholder must be substituted")
        XCTAssertTrue(src.contains("themeColor"))
        XCTAssertTrue(src.contains("shell:title"))
    }

    func testCustomQueryKeysReachTheScript() {
        var queries = ShellQuery.defaults
        queries["hero"] = ShellQuery([.init(#"meta[property="og:image"]"#, attribute: "content")])
        let src = ShellBridge.source(queries: queries)
        XCTAssertTrue(src.contains("og:image"), "the escape hatch must actually ship")
    }

    func testQueryTableRoundTrips() throws {
        let data = try JSONEncoder().encode(ShellQuery.defaults)
        let back = try JSONDecoder().decode([String: ShellQuery].self, from: data)
        XCTAssertEqual(back, ShellQuery.defaults)
    }
}

final class WireToleranceTests: XCTestCase {
    func testUnknownPresentationDegrades() {
        // Main doc §9: an old app against a new server ignores new vocabulary.
        XCTAssertNil(ShellPresentation(rawValue: "hologram"))
        XCTAssertEqual(ShellPresentation(rawValue: "push"), .push)
    }

    func testStateDecodesWithNullValuesAndUnknownFields() throws {
        let json = """
        {"url":"https://x/","values":{"title":"T","themeColor":null,"present":null},
         "tabs":[{"id":"a","label":"A","icon":null,"href":"/a","active":true}],
         "nav":null,"someFutureField":123}
        """.data(using: .utf8)!
        let state = try JSONDecoder().decode(ShellState.self, from: json)
        XCTAssertEqual(state.title, "T")
        XCTAssertNil(state.themeColor)
        XCTAssertEqual(state.tabs.first?.id, "a")
        XCTAssertTrue(state.tabs.first?.active == true)
    }
}

/// data-shell-under: a deep-link push synthesizes its declared
/// parent beneath the destination — and skips the synthesis when the lane
/// is already there, or the destination IS the parent.
@MainActor
final class UnderSynthesisTests: XCTestCase {
    private let origin = URL(string: "https://x.test")!
    private var chat: URL { URL(string: "https://x.test/workspace/workspace's/1/chats/9")! }
    private var threads: URL { URL(string: "https://x.test/workspace/workspace's/1/threads")! }

    func testDeepLinkPushSynthesizesDeclaredParent() {
        let model = ShellStackModel(origin: origin)
        model.present(chat, as: .push, under: threads)
        XCTAssertEqual(model.visible.path.count, 2, "parent + destination")
        XCTAssertEqual(model.visible.path.first?.requestedURL?.path, threads.path)
        XCTAssertEqual(model.visible.path.last?.requestedURL?.path, chat.path)
    }

    func testInContextPushSkipsSynthesis() {
        // The rail case: the lane already sits on the threads list.
        let model = ShellStackModel(origin: origin)
        model.root.load(threads)
        model.present(chat, as: .push, under: threads)
        XCTAssertEqual(model.visible.path.count, 1, "single push, no duplicate parent")
        XCTAssertEqual(model.visible.path.last?.requestedURL?.path, chat.path)
    }

    func testPushOntoTheParentItselfSkipsSynthesis() {
        // The hub's empty-state link can land ON the threads list.
        let model = ShellStackModel(origin: origin)
        model.present(threads, as: .push, under: threads)
        XCTAssertEqual(model.visible.path.count, 1, "the destination IS the parent")
    }

    func testPlainPushIsUntouched() {
        let model = ShellStackModel(origin: origin)
        model.present(chat, as: .push)
        XCTAssertEqual(model.visible.path.count, 1)
    }
}

/// The `action` message (interfaces §5): server-driven native acts.
@MainActor
final class ActionTests: XCTestCase {
    func testUnknownActionDegradesToNothing() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.handleAction("frobnicate")
        XCTAssertNil(model.externalURL)
    }

    // The checkout round trip's verbs stayed on feat/apple-shell. On main
    // they are names like any other unknown one: a page script calling
    // them opens nothing (adversarial review, 2026-10-06).
    func testTheRoundTripsVerbsDoNothingOnMain() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.handleAction("open-external", params: ["href": "https://x.test/phish"])
        XCTAssertNil(model.externalURL)
        model.externalURL = .init(url: URL(string: "https://elsewhere.test/")!)
        model.handleAction("dismiss-external")
        XCTAssertNotNil(model.externalURL, "only the person closes the in-app browser")
    }
}

/// Same origin is scheme, host and port (Origin.swift).
@MainActor
final class OriginTests: XCTestCase {
    private let model = ShellStackModel(origin: URL(string: "https://x.test")!)

    func testOurOwnOriginLoads() {
        guard case .allow = model.decide(URL(string: "https://x.test/workspaces")!) else {
            return XCTFail("our own page must load in the shell")
        }
    }

    func testAnotherSchemeOrPortOfOurHostIsElsewhere() {
        for url in ["http://x.test/", "https://x.test:8443/", "https://evil.x.test/"] {
            guard case .external = model.decide(URL(string: url)!) else {
                return XCTFail("\(url) must leave the shell")
            }
        }
    }

    func testDefaultPortsMatchTheirScheme() {
        XCTAssertTrue(URL(string: "https://x.test:443/a")!.isSameOrigin(as: URL(string: "https://x.test")!))
        XCTAssertFalse(URL(string: "https://x.test:80/a")!.isSameOrigin(as: URL(string: "https://x.test")!))
    }
}

/// A finger-down is not a tap (adversarial review, 2026-10-06).
@MainActor
final class PrewarmTests: XCTestCase {
    // WebKit asks the navigation policy asynchronously, so each test gives
    // a warmed load time to reach it before checking nothing happened.
    func testPrewarmOfAnotherOriginOpensNothing() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        // iOS presents the in-app browser; macOS hands the URL to the system.
        var handedOff = false
        model.configuration.openExternally = { _ in handedOff = true }
        model.root.onEvent?(model.root, .prewarm(URL(string: "https://elsewhere.test/x")!))
        let opened = await eventually(.seconds(2)) { model.externalURL != nil || handedOff }
        XCTAssertFalse(opened, "a touch-down must not open a browser")
    }

    func testAHeldLinkIsPreviewedInTheScreenItThenOpensIn() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "press", "href": "https://x.test/turns/3", "present": "sheet"])
        let link = model.root.pressed
        XCTAssertEqual(link?.present, .sheet)

        let seen = model.root.peek?(link!)
        XCTAssertNotNil(seen)
        XCTAssertNil(model.sheet, "a preview is not the sheet yet")

        model.root.peekEnded?(seen!, link)
        XCTAssertTrue(model.sheet === seen, "the preview becomes the sheet")
        XCTAssertNil(model.peeked)
    }

    func testAHeldLinkLetGoOpensNothingAndOneToAnotherOriginIsNotPreviewed() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "press", "href": "https://x.test/agents/9", "present": "push"])
        let seen = model.root.peek?(model.root.pressed!)
        model.root.peekEnded?(seen!, nil)
        XCTAssertNil(model.peeked)
        XCTAssertTrue(model.visible.path.isEmpty)

        model.root.receive(["kind": "press", "href": "https://elsewhere.test/x", "present": "push"])
        XCTAssertNil(model.root.peek?(model.root.pressed!), "a hold opens no browser")

        model.root.receive(["kind": "press", "href": "https://x.test/a", "present": "external"])
        XCTAssertNil(model.root.pressed, "only a link that opens as a screen is held")
    }

    /// A finger on a row in a phone's drawer starts loading the page; the
    /// tap shows that screen, not a second copy beside a hidden first one.
    /// Until the tap it is offstage, and so is a held link's preview.
    func testTheDrawersHeadStartIsTheScreenTheTapShows() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false
        let tabs: [[String: Any]] = [
            ["id": "agents", "label": "Agents", "section": "Agents", "href": "https://x.test/agents",
             "root": "https://x.test/", "active": true]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/", "values": [:], "tabs": tabs, "header": NSNull()])
        let lane = model.lanes[0]
        model.openDrawer(lane.id)
        let drawer = try XCTUnwrap(model.lanes[0].drawer)
        let limit = ShellStackModel.arrivalLimit
        ShellStackModel.arrivalLimit = .milliseconds(40)
        defer { ShellStackModel.arrivalLimit = limit }

        drawer.onEvent?(drawer, .prewarm(URL(string: "https://x.test/agents/2")!))
        drawer.receive(["kind": "press", "href": "https://x.test/agents/2", "present": "push"])
        let ahead = try XCTUnwrap(drawer.peek?(drawer.pressed!), "the preview is the head start")
        XCTAssertTrue(ahead.offstage, "loaded ahead, not shown")
        drawer.peekEnded?(ahead, drawer.pressed)

        XCTAssertTrue(model.lanes[0].arriving === ahead || model.lanes[0].root === ahead,
                      "the tap shows the screen the finger began loading")
        XCTAssertFalse(ahead.offstage, "shown, it speaks for itself")
        let landed = await eventually(.seconds(2)) { model.lanes[0].root === ahead }
        XCTAssertTrue(landed)

        // Without a hold: the finger-down's screen is the one the tap shows.
        model.openDrawer(lane.id)
        drawer.onEvent?(drawer, .prewarm(URL(string: "https://x.test/agents/3")!))
        drawer.receive(["kind": "navigate", "href": "https://x.test/agents/3", "present": "push"])
        let next = try XCTUnwrap(model.lanes[0].arriving ?? model.lanes[0].root)
        XCTAssertEqual(next.requestedURL?.path, "/agents/3")
        XCTAssertFalse(next.offstage)
        XCTAssertNil(model.prewarmed?.screen, "no second, hidden copy left loading")
    }

    func testPrewarmNeverRunsAnInterceptor() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        var ran = false
        model.configuration.interceptors.append { url in
            url.path() == "/sign-in/google" ? .handle { ran = true } : nil
        }
        model.root.onEvent?(model.root, .prewarm(URL(string: "https://x.test/sign-in/google")!))
        let fired = await eventually(.seconds(2)) { ran }
        XCTAssertFalse(fired, "an interceptor acts on a tap, not a touch-down")
    }
}

/// Polls until `condition` holds or `timeout` passes. Fixed sleeps sat
/// a few hundred milliseconds past the timer they waited on and failed on
/// a cold simulator.
@MainActor
func eventually(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}

/// Sheet flows declare their own completion (ADR 0009 §5): a sheet lives
/// while its documents declare shell:present=sheet; the first document
/// without the declaration is the landing.
@MainActor
final class SheetCompletionTests: XCTestCase {
    func testADownloadIsNamedSoTheSystemKnowsItsType() {
        XCTAssertEqual(ShellScreen.fileName("chart", type: "image/png"), "chart.png")
        XCTAssertEqual(ShellScreen.fileName("report.pdf", type: "image/png"), "report.pdf", "its own ending stands")
        XCTAssertEqual(ShellScreen.fileName("../../etc/passwd", type: nil), "passwd", "no folders in a name")
        XCTAssertEqual(ShellScreen.fileName("", type: "image/jpeg"), "download.jpeg")
        XCTAssertEqual(ShellScreen.fileName(".hidden", type: nil), "download")
    }

    private func state(url: String, present: String?) -> ShellState {
        var values: [String: String?] = [:]
        values["present"] = present
        return ShellState(url: url, values: values, tabs: [])
    }

    func testSheetHoldsWhileDocumentsDeclare() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/workspace/launch")!, as: .sheet)
        let sheet = model.sheet!
        sheet.onEvent?(sheet, .state(state(url: "https://x.test/workspace/launch", present: "sheet")))
        XCTAssertNotNil(model.sheet)
        sheet.onEvent?(sheet, .state(state(url: "https://x.test/workspace/orgs/1/brains/new", present: "sheet")))
        XCTAssertNotNil(model.sheet, "flow pages keep the sheet up")
    }

    func testSheetDismissesAndLandsWhenDeclarationStops() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/workspace/launch")!, as: .sheet)
        let sheet = model.sheet!
        sheet.onEvent?(sheet, .state(state(url: "https://x.test/workspace/workspace's/9/chats", present: nil)))
        let landed = await eventually { model.root.requestedURL?.path == "/workspace/workspace's/9/chats" }
        XCTAssertTrue(landed, "after the settle, the root loads where the flow ended")
        // The sheet stays up until the screen beneath has the landing: no
        // stale page, no blank.
        XCTAssertNotNil(model.sheet, "the sheet waits for the screen beneath")
        model.root.onEvent?(model.root, .state(state(url: "https://x.test/workspace/workspace's/9/chats", present: nil)))
        XCTAssertNil(model.sheet, "the screen beneath has the landing; the sheet goes")
    }

    /// The landing never paints in the sheet: from the moment a new
    /// document is on its way until the screen beneath has it, the sheet's
    /// web view is behind its wash.
    func testTheSheetIsConcealedWhileADocumentIsOnItsWayAndWhileTheLandingLoadsBeneath() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/sign-in")!, as: .sheet)
        let sheet = model.sheet!
        XCTAssertFalse(model.sheetConcealed, "its first document shows as it comes")
        sheet.receive(["kind": "state", "url": "https://x.test/sign-in", "values": ["present": "sheet"], "tabs": [], "header": NSNull()])
        sheet.webView(sheet.webView, didStartProvisionalNavigation: nil)
        XCTAssertTrue(sheet.documentPending)
        XCTAssertTrue(model.sheetConcealed, "a document on its way may be the landing")
        sheet.receive(["kind": "state", "url": "https://x.test/sign-in/email", "values": ["present": "sheet"], "tabs": [], "header": NSNull()])
        XCTAssertFalse(sheet.documentPending)
        XCTAssertFalse(model.sheetConcealed, "a flow page shows")
        sheet.webView(sheet.webView, didStartProvisionalNavigation: nil)
        sheet.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertTrue(model.sheetConcealed, "the landing stays behind the wash while it loads beneath")
        let landed = await eventually { model.root.requestedURL?.path == "/users/2/workspaces" }
        XCTAssertTrue(landed)
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertNil(model.sheet)
    }

    /// A landing that declares `push` is pushed over the screen beneath,
    /// which keeps its page; a landing that declares nothing still loads
    /// in place (old servers depend on it, the test above).
    func testALandingThatDeclaresPushIsPushedOverTheScreenBeneath() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/agents", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.present(URL(string: "https://x.test/agents/new")!, as: .sheet)
        let sheet = model.sheet!
        sheet.receive(["kind": "state", "url": "https://x.test/agents/new", "values": ["present": "sheet"], "tabs": [], "header": NSNull()])
        sheet.receive(["kind": "state", "url": "https://x.test/agents/9", "values": ["present": "push"], "tabs": hubTabs, "header": NSNull()])
        XCTAssertTrue(model.sheetConcealed, "the landing stays behind the wash while it loads")
        let pushed = await eventually { model.visible.path.last?.requestedURL?.path == "/agents/9" }
        XCTAssertTrue(pushed)
        XCTAssertEqual(model.root.state?.url, "https://x.test/agents", "the screen beneath keeps its page; ‹ goes back to it")
        XCTAssertNotNil(model.sheet, "the sheet waits for the landing to report")
        model.visible.path.last!.receive(["kind": "state", "url": "https://x.test/agents/9", "values": ["present": "push"], "tabs": hubTabs, "header": NSNull()])
        XCTAssertNil(model.sheet)
        XCTAssertEqual(model.visible.path.count, 1)
    }

    /// How a page opens is the link's word, never the page's: a document
    /// that declares sheet, loaded in an ordinary screen (Browse all in the
    /// Mac rail opens the store in place), stays where it was loaded.
    func testADocumentNeverPromotesItselfIntoASheet() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/applications", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/applications/new", "values": ["present": "sheet"], "tabs": hubTabs, "header": NSNull()])
        XCTAssertNil(model.sheet, "the page's word keeps a sheet up; it never opens one")
        XCTAssertEqual(model.root.state?.url, "https://x.test/users/2/applications/new")
    }

    /// The page's heading is the large title, and its top edge the bar's
    /// divider: both reported by the page, read by the screen.
    func testThePageReportsItsHeadingAndItsTopEdge() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        XCTAssertFalse(model.root.headingVisible)
        XCTAssertTrue(model.root.atTop)
        model.root.receive(["kind": "heading", "visible": true, "text": "Connectors"])
        XCTAssertTrue(model.root.headingVisible, "the bar's title stays blank")
        XCTAssertEqual(model.root.headingText, "Connectors")
        model.root.receive(["kind": "heading", "visible": false])
        XCTAssertFalse(model.root.headingVisible, "scrolled away: the bar says it")
        model.root.receive(["kind": "edge", "top": false])
        XCTAssertFalse(model.root.atTop, "content under the bar: the divider shows")
        model.root.receive(["kind": "edge", "top": true])
        XCTAssertTrue(model.root.atTop)
    }

    /// Switching accounts is a link into the other account's pages; the
    /// lanes that were not navigated re-root from the new document's bar.
    func testSwitchingAccountsRerootsTheOtherLanes() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        func tabs(for user: Int, active: String) -> [[String: Any]] {
            [
                ["id": "workspaces", "label": "Workspaces", "href": "https://x.test/users/\(user)/workspaces", "active": active == "workspaces"],
                ["id": "tools", "label": "Tools", "href": "https://x.test/users/\(user)/tools", "active": active == "tools"],
                ["id": "account", "label": "Account", "href": "https://x.test/accounts/users/\(user)", "active": active == "account"]
            ]
        }
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": tabs(for: 1, active: "workspaces"), "header": NSNull()])
        model.activateTab("tools")
        let tools = model.lanes.first(where: { $0.boundTab == "tools" })!.root
        tools.receive(["kind": "state", "url": "https://x.test/users/1/tools", "values": [:], "tabs": tabs(for: 1, active: "tools"), "header": NSNull()])
        tools.receive(["kind": "navigate", "href": "https://x.test/users/1/applications", "present": "push"])
        XCTAssertEqual(model.lanes.first(where: { $0.boundTab == "tools" })!.path.count, 1)
        model.activateTab("account")
        let account = model.lanes.first(where: { $0.boundTab == "account" })!.root
        account.receive(["kind": "state", "url": "https://x.test/accounts/users/1", "values": [:], "tabs": tabs(for: 1, active: "account"), "header": NSNull()])

        // The switch: the account lane's document is now the OTHER account's hub.
        account.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": tabs(for: 2, active: "workspaces"), "header": NSNull()])

        // Account 1's stacks are parked, not reset or reloaded: in view is
        // only the lane that carried the switch, as account 2's Workspaces.
        XCTAssertEqual(model.activeAccount, "2")
        XCTAssertNil(model.lanes.first(where: { $0.boundTab == "tools" }), "account 1's Tools is parked, not shown as account 2's")
        XCTAssertEqual(model.lanes.count, 1)
        XCTAssertEqual(model.lanes.first?.boundTab, "workspaces")
        XCTAssertEqual(model.lanes.first?.root.state?.url, "https://x.test/users/2/workspaces")
        XCTAssertTrue(model.lanes.first?.root === account, "the lane that carried the switch is the one in view")
        XCTAssertEqual(tools.requestedURL?.path, "/users/1/tools", "the parked Tools lane was not touched")

        // Account 2 gets its own Tools on demand.
        model.activateTab("tools")
        let tools2 = model.lanes.first(where: { $0.boundTab == "tools" })!.root
        XCTAssertEqual(tools2.requestedURL?.path, "/users/2/tools")
        tools2.receive(["kind": "state", "url": "https://x.test/users/2/tools", "values": [:], "tabs": tabs(for: 2, active: "tools"), "header": NSNull()])

        // Switching back restores account 1's stacks as they were: Tools
        // still has its pushed screen.
        model.activateTab("account")
        let account2 = model.lanes.first(where: { $0.boundTab == "account" })!.root
        account2.receive(["kind": "state", "url": "https://x.test/accounts/users/2", "values": [:], "tabs": tabs(for: 2, active: "account"), "header": NSNull()])
        account2.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": tabs(for: 1, active: "workspaces"), "header": NSNull()])
        XCTAssertEqual(model.activeAccount, "1")
        let toolsLane = model.lanes.first(where: { $0.boundTab == "tools" })!
        XCTAssertTrue(toolsLane.root === tools, "account 1's Tools lane is back, the same screen")
        XCTAssertEqual(toolsLane.path.count, 1, "with the screen pushed over it")
        XCTAssertTrue(model.lanes.allSatisfy { $0.boundTab != nil }, "no lane lingers with no tab (account 1's old hub gave its tab to the page that came back)")
        XCTAssertEqual(model.lanes.first(where: { $0.boundTab == "workspaces" })?.root.state?.url, "https://x.test/users/1/workspaces")
        XCTAssertNil(model.lanes.first(where: { $0.root === tools2 }), "account 2's Tools is parked now")
    }

    /// A wide window keeps the web's chrome: the
    /// masthead and rails are the way around, so a root's own ‹ (the phone
    /// header's way back out) stays out of the toolbar there, as that
    /// header is not shown in a browser at that width either. A phone's
    /// bar hides the header, so the ‹ moves up into the bar.
    func testARootsOwnBackIsDrawnInTheBarOnAPhoneAndNeverOnAWideWindow() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false
        XCTAssertTrue(model.pageBackInBar, "a phone's bar stands in for the hidden header, ‹ included")
        model.wideLayout = true
        XCTAssertFalse(model.pageBackInBar, "a Mac's toolbar holds the title and the sidebar's fold; the masthead is the way back")
        XCTAssertTrue(model.barPresent, "and the page's own account item stays off the toolbar: the masthead draws you")
    }

    /// A wide window is titled by its page: the document's title with the site's suffix off, and the
    /// workspace's name off its tail, since the rail already says it.
    func testAWideWindowIsTitledByItsPageNotTheWorkspace() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.titleTransform = { $0.components(separatedBy: " · ").first ?? $0 }
        XCTAssertEqual(model.wideTitle(document: "Memory: Ada's agent · an agent that remembers for you", header: "Ada's agent"), "Memory")
        XCTAssertEqual(model.wideTitle(document: "Paul Graham: Ada's agent · an agent that remembers for you", header: "Ada's agent"), "Paul Graham")
        // A chat's header is the chat, and the workspace follows it in
        // the document's title: the chat's name alone.
        XCTAssertEqual(model.wideTitle(document: "Morning brief: Harbor & Pine · a workspace that remembers for you", header: "Morning brief"), "Morning brief")
        XCTAssertEqual(model.wideTitle(document: "Tools · an agent that remembers for you", header: nil), "Tools")
        XCTAssertEqual(model.wideTitle(document: "", header: "Ada's agent"), "Ada's agent", "a document with no title keeps the header's word")
        XCTAssertEqual(model.wideTitle(document: nil, header: nil), "")
    }

    /// One toolbar on a wide window: the masthead's
    /// Workspaces | Tools is the toolbar's segmented switch, lit for the
    /// visible lane's section; you at its edge opens the switcher, the
    /// Account tab's own page, as the web's corner does, since a wide
    /// window has no drawer to hold it.
    func testAWideWindowsToolbarSwitchesSectionsAndItsYouOpensTheSwitcher() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        let tabs: [[String: Any]] = [
            ["id": "workspaces", "label": "Workspace", "section": "Workspaces", "href": "https://x.test/users/1/workspaces",
             "root": "https://x.test/users/1/workspaces/5/threads", "active": true],
            ["id": "tools", "label": "Tools", "section": "Tools", "href": "https://x.test/users/1/tools", "active": false],
            ["id": "account", "label": "Account", "section": "Accounts", "href": "https://x.test/accounts/users/1",
             "root": "https://x.test/users/1", "detail": "ada@x.test", "active": false]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces/5/threads", "values": [:], "tabs": tabs, "header": NSNull()])
        XCTAssertEqual(model.sectionTabs.map(\.id), ["workspaces", "tools"], "the switch holds the sections; you stands apart")
        XCTAssertEqual(model.sectionTabs.map { $0.section ?? $0.label }, ["Workspaces", "Tools"], "worded as the masthead was")
        XCTAssertEqual(model.activeSection, "workspaces")
        XCTAssertEqual(model.accountDetail, "ada@x.test", "you is worded from the tab, on a chat page whose header has no account item")

        model.activateTab("tools")
        XCTAssertEqual(model.activeSection, "tools", "the switch lights the lane it opened")
        XCTAssertEqual(model.visible.root.requestedURL?.absoluteString, "https://x.test/users/1/tools")

        // The section already lit, clicked again: its own list, as the
        // web's masthead tab and a phone's re-tapped tab do.
        model.activateTab("tools", page: true)
        XCTAssertEqual(model.visible.boundTab, "tools")
        XCTAssertEqual(model.visible.root.requestedURL?.absoluteString, "https://x.test/users/1/tools")
        model.activateTab("workspaces", page: true)
        XCTAssertEqual(model.visible.boundTab, "workspaces")
        XCTAssertTrue(model.visible.path.isEmpty, "back to the list, nothing pushed over it")
        XCTAssertEqual(model.visible.root.requestedURL?.absoluteString, "https://x.test/users/1/workspaces",
                       "the workspaces list, not the workspace the tab roots")

        model.activateTab("account", page: true)
        XCTAssertEqual(model.visible.boundTab, "account")
        XCTAssertEqual(model.visible.root.requestedURL?.absoluteString, "https://x.test/accounts/users/1",
                       "you opens the switcher, the tab's own page, not the account page the tab roots on a phone")
        XCTAssertNil(model.activeSection, "no section is lit on the switcher")
    }

    /// A wide window whose page names its sidebar as a page of its own
    /// (`data-shell-pane`): the split's sidebar is that page, a row picked
    /// in it takes the main screen there in place, the inspector follows the
    /// main screen's page, and the bus carries a message between them.
    func testPanesSplitAWideWindowAndTheBusRunsBetweenThem() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "https://x.test/threads", "inspector": "https://x.test/threads/7/details"]])
        XCTAssertTrue(model.splits(model.lanes[0]), "a declared sidebar splits a wide window")
        XCTAssertFalse(model.hasDrawer(model.root), "no screen pulled in from the edge: the split has the sidebar")
        let sidebar = model.lanes[0].drawer!
        XCTAssertEqual(sidebar.requestedURL?.path, "/threads")
        XCTAssertEqual(sidebar.pane, "sidebar")
        let inspector = model.lanes[0].inspector!
        XCTAssertEqual(inspector.requestedURL?.path, "/threads/7/details")
        XCTAssertEqual(inspector.pane, "inspector")
        XCTAssertTrue(model.hasInspectorPane(model.root))

        // A row in the sidebar: the main screen goes there in place, the
        // sidebar stays the page it was.
        sidebar.receive(["kind": "navigate", "href": "https://x.test/threads/8", "present": "push"])
        XCTAssertEqual(model.root.requestedURL?.path, "/threads/8", "the main screen took the row")
        XCTAssertTrue(model.lanes[0].path.isEmpty, "not a push over it")
        XCTAssertTrue(model.lanes[0].drawer === sidebar)
        XCTAssertEqual(sidebar.requestedURL?.path, "/threads")

        // The main screen's new page names its own details: the inspector goes there.
        model.root.receive(["kind": "state", "url": "https://x.test/threads/8", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "https://x.test/threads", "inspector": "https://x.test/threads/8/details"]])
        XCTAssertTrue(model.lanes[0].inspector === inspector, "one inspector, moved")
        XCTAssertEqual(inspector.requestedURL?.path, "/threads/8/details")

        // The bus: from the sidebar to the main screen, and to every other.
        let (from, toMain) = model.busTargets(from: sidebar, to: "main")
        XCTAssertEqual(from, "sidebar")
        XCTAssertTrue(toMain.count == 1 && toMain[0] === model.root)
        let (_, toAll) = model.busTargets(from: sidebar, to: "*")
        XCTAssertEqual(toAll.count, 2, "the main screen and the inspector, never itself")
        XCTAssertFalse(toAll.contains { $0 === sidebar })
        let (fromInspector, toSidebar) = model.busTargets(from: inspector, to: "sidebar")
        XCTAssertEqual(fromInspector, "inspector")
        XCTAssertTrue(toSidebar.first === sidebar)

        // A page that names no inspector: the column closes.
        model.root.receive(["kind": "state", "url": "https://x.test/settings", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "https://x.test/threads"]])
        XCTAssertNil(model.inspectorURL(for: model.lanes[0]))
        XCTAssertFalse(model.hasInspectorPane(model.root))
        XCTAssertNil(model.lanes[0].inspector, "its page goes with it, connection and all")

        // And one that names no sidebar: the split ends and the sidebar goes.
        model.root.receive(["kind": "state", "url": "https://x.test/settings", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertFalse(model.splits(model.lanes[0]))
        XCTAssertNil(model.lanes[0].drawer)
    }

    /// A split's sidebar has the items its own page declares, in the bar
    /// over its column; the main page's items stay the main page's. A phone,
    /// whose sidebar is a drawer with no bar of its own, draws none.
    func testASidebarPanesItemsAreItsOwn() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [],
                            "header": ["title": "Seven", "items": [["id": "share", "label": "Share", "icon": "share"]]],
                            "panes": ["sidebar": "https://x.test/threads"]])
        let sidebar = model.lanes[0].drawer!
        XCTAssertEqual(model.paneItems(sidebar), [], "none until its page says")
        sidebar.receive(["kind": "state", "url": "https://x.test/threads", "values": [:], "tabs": [],
                         "header": ["title": "Threads", "items": [
                            ["id": "add", "label": "New thread", "icon": "plus", "href": "/threads/new"],
                            ["id": "sidebar", "label": "Sidebar", "icon": "sidebar"],
                            ["id": "back", "label": "Back", "icon": "back"]]]])
        XCTAssertEqual(model.paneItems(sidebar).map(\.id), ["add"], "its own items; the folds are the split's, and no way back")
        XCTAssertEqual(model.paneItems(sidebar).first?.label, "New thread")
        XCTAssertEqual(model.root.state?.header?.trailing.map(\.id), ["share"], "the main page keeps its own")
        XCTAssertEqual(model.paneItems(model.root), [], "the main screen is not a pane")
        XCTAssertEqual(model.paneItems(nil), [])

        model.wideLayout = false
        XCTAssertEqual(model.paneItems(sidebar), [], "a narrow window has no bar over a sidebar")

        // The pane's page is told its items are drawn, so it hides its own.
        XCTAssertTrue(ShellBridge.source(queries: ShellQuery.defaults).contains(#"if (mode === "sidebar") { html.classList.add("shell-pane-items"); }"#))
    }

    /// On a phone the drawer is the sidebar: it is told where the main
    /// screen is, as a split's sidebar is, so it can light the page open.
    func testAPhonesDrawerIsToldWhereTheMainScreenIs() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false
        let tabs: [[String: Any]] = [
            ["id": "agents", "label": "Agents", "section": "Agents", "href": "https://x.test/agents",
             "root": "https://x.test/", "active": true]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/", "values": [:], "tabs": tabs, "header": NSNull()])
        let lane = model.lanes[0]
        let drawer = model.prepareDrawer(lane.id)
        XCTAssertNotNil(drawer, "a phone's drawer, the screen to the left")
        XCTAssertTrue(model.panesTold(model.lanes[0]).contains { $0 === drawer }, "the drawer is told")
        XCTAssertNil(model.lanes[0].inspector, "no inspector on a phone")
    }

    /// Only a screen standing in the window speaks on the bus, and a pane
    /// is never an address an interceptor would take.
    func testTheBusHearsOnlyScreensInTheWindowAndPanesGoThroughTheResolver() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        var intercepted = false
        model.configuration.interceptors.append { url in
            guard url.path.hasPrefix("/pay") else { return nil }
            return .handle { intercepted = true }
        }
        model.wideLayout = true
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "/threads", "inspector": "https://x.test/pay/7"]])
        XCTAssertEqual(model.lanes[0].drawer?.requestedURL?.path, "/threads", "an address relative to the origin")
        XCTAssertNil(model.lanes[0].inspector, "an interceptor's address is never loaded as a pane")
        XCTAssertFalse(intercepted, "nor its action run without a tap")

        // A screen under a push says nothing; the one on top is the main screen.
        let under = model.root
        let pushed = ShellScreen(origin: model.origin)
        model.lanes[0].path.append(pushed)
        XCTAssertTrue(model.busTargets(from: under, to: "*").1.isEmpty, "a screen under a push is not in view")
        XCTAssertEqual(model.busTargets(from: pushed, to: "sidebar").0, "main")
        // One that is no part of the window says nothing either.
        XCTAssertTrue(model.busTargets(from: ShellScreen(origin: model.origin), to: "*").1.isEmpty)
    }

    /// A window narrower than its columns puts the inspector away first,
    /// then the sidebar, and brings them back as it widens; a column a
    /// person opens is kept, and the other gives way.
    func testColumnsGiveWayToTheMainPage() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "/threads", "inspector": "/threads/7/details"]])
        let floor = ShellStackModel.mainMinWidth
        model.inspectorShown = true
        model.fit(width: 280 + 320 + floor + 10)
        XCTAssertTrue(model.inspectorPresented)
        XCTAssertEqual(model.sidebarColumns, .all)
        model.fit(width: 280 + floor + 10)
        XCTAssertFalse(model.inspectorPresented, "the inspector goes first")
        XCTAssertTrue(model.inspectorShown, "still wanted: the width put it away, not the person")
        XCTAssertEqual(model.sidebarColumns, .all)
        model.fit(width: floor + 10)
        XCTAssertEqual(model.sidebarColumns, .detailOnly, "then the sidebar")
        model.fit(width: 280 + 320 + floor + 10)
        XCTAssertEqual(model.sidebarColumns, .all, "both back as it widens")
        XCTAssertTrue(model.inspectorPresented)
        // Narrow again, and the person opens the inspector: the sidebar gives way.
        model.fit(width: 320 + floor + 10)
        XCTAssertFalse(model.inspectorPresented)
        model.showInspector(true)
        XCTAssertTrue(model.inspectorPresented)
        XCTAssertEqual(model.sidebarColumns, .detailOnly)
    }

    /// An iPad's window is one of a few widths the system gives it, and the
    /// system splits it in each: the sidebar stays beside the page in a
    /// portrait iPad and through every turn of it, never folded for width
    /// (folded, the split put it back and the page ran out of its column).
    /// Only an inspector a person opens folds it, and closed, it is back.
    func testAnIPadKeepsItsSidebarAtEveryWidth() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        model.widthFoldsSidebar = false
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "/threads", "inspector": "/threads/7/details"]])
        for width: CGFloat in [1376, 820, 1180, 744, 820] {
            model.fit(width: width)
            XCTAssertEqual(model.sidebarColumns, .all, "the sidebar stays at \(width)")
        }
        // An inspector a person opens where both will not fit: the sidebar
        // gives way while it is open, and comes back when it closes.
        model.showInspector(true)
        XCTAssertTrue(model.inspectorPresented)
        XCTAssertEqual(model.sidebarColumns, .detailOnly)
        model.showInspector(false)
        XCTAssertEqual(model.sidebarColumns, .all)
        // Turned again: still there.
        model.fit(width: 1180)
        model.fit(width: 820)
        XCTAssertEqual(model.sidebarColumns, .all)
    }

    /// A phone keeps the page's columns to the page: no split, whatever it declares.
    func testAPhoneIgnoresPanes() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "https://x.test/threads", "inspector": "https://x.test/threads/7/details"]])
        XCTAssertFalse(model.splits(model.lanes[0]))
        XCTAssertNil(model.lanes[0].inspector)
        XCTAssertNil(model.inspectorURL(for: model.lanes[0]))
    }

    /// The screen to the left: a tab that names a root
    /// opens it, its own page is the drawer beside it, a link followed in
    /// the drawer opens on the main screen and the drawer closes.
    func testATabWithARootOpensItAndItsOwnPageIsTheScreenToTheLeft() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false // a phone: a Mac's sidebar is its own version of this
        let tabs: [[String: Any]] = [
            ["id": "workspaces", "label": "Workspace", "section": "Workspaces", "sectionIcon": "workspaces",
             "href": "https://x.test/users/1/workspaces",
             "root": "https://x.test/users/1/workspaces/5/threads", "active": true],
            ["id": "tools", "label": "Tools", "href": "https://x.test/users/1/tools", "active": false],
            ["id": "account", "label": "Account", "section": "Accounts", "sectionIcon": "accounts",
             "href": "https://x.test/accounts/users/1",
             "root": "https://x.test/users/1", "active": false]
        ]
        // The first document is the workspace itself: it is the Workspaces tab's root.
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces/5/threads", "values": [:], "tabs": tabs, "header": NSNull()])
        XCTAssertEqual(model.lanes.first?.boundTab, "workspaces", "a tab's root binds the lane as its href does")
        // The drawer's button is the thing you switch among, named for the
        // section: the tab names the place.
        XCTAssertEqual(model.drawerLabel(model.root), "Workspaces")
        XCTAssertEqual(model.drawerIcon(model.root), "workspaces")
        XCTAssertEqual(ShellIconMap.symbol(for: "workspaces"), "rectangle.2.swap", "the act of switching, not a menu, not a refresh")
        XCTAssertEqual(ShellIconMap.symbol(for: "accounts"), "rectangle.2.swap")
        XCTAssertTrue(model.hasDrawer(model.root))
        XCTAssertEqual(model.drawerURL(for: model.lanes[0])?.path, "/users/1/workspaces", "the tab's own page is the drawer")
        XCTAssertEqual(model.drawerLabel(model.root), "Workspaces")

        // Tools names no root: no drawer, as before.
        model.activateTab("tools")
        let tools = model.lanes.first(where: { $0.boundTab == "tools" })!
        XCTAssertEqual(tools.root.requestedURL?.path, "/users/1/tools")
        XCTAssertFalse(model.hasDrawer(tools.root))

        // Account opens the person's page, not the switcher.
        model.activateTab("account")
        let account = model.lanes.first(where: { $0.boundTab == "account" })!
        XCTAssertEqual(account.root.requestedURL?.path, "/users/1", "the tab opens its root")
        XCTAssertEqual(model.drawerURL(for: account)?.path, "/accounts/users/1")

        // Open it: the drawer screen is made once and loads the tab's page.
        model.openDrawer(account.id)
        XCTAssertEqual(model.drawerLaneID, account.id)
        let drawer = model.lanes.first(where: { $0.id == account.id })!.drawer!
        XCTAssertTrue(drawer.isDrawer)
        XCTAssertEqual(drawer.requestedURL?.path, "/accounts/users/1")

        // A push followed in the drawer opens on the main screen; the drawer
        // closes. The page loads off screen first: the drawer and the root
        // stay until it has drawn, or the limit passes.
        let limit = ShellStackModel.arrivalLimit
        ShellStackModel.arrivalLimit = .milliseconds(40)
        defer { ShellStackModel.arrivalLimit = limit }
        drawer.receive(["kind": "navigate", "href": "https://x.test/users/2/workspaces", "present": "push"])
        let waiting = model.lanes.first(where: { $0.id == account.id })!
        XCTAssertEqual(model.drawerLaneID, account.id, "the drawer stays while the page loads")
        XCTAssertEqual(waiting.root.requestedURL?.path, "/users/1", "and so does the root")
        XCTAssertEqual(waiting.arriving?.requestedURL?.path, "/users/2/workspaces")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(model.drawerLaneID)
        let after = model.lanes.first(where: { $0.id == account.id })!
        XCTAssertEqual(after.root.requestedURL?.path, "/users/2/workspaces", "the main screen took the link")
        XCTAssertTrue(after.path.isEmpty, "not a push over it")
        XCTAssertTrue(after.drawer === drawer, "the drawer screen is kept")

        // A sheet from the drawer rises over the main screen, drawer closed.
        model.openDrawer(account.id)
        XCTAssertEqual(model.drawerLaneID, account.id)
        drawer.receive(["kind": "navigate", "href": "https://x.test/users/1/workspaces/new", "present": "sheet"])
        XCTAssertNil(model.drawerLaneID)
        XCTAssertEqual(model.sheet?.requestedURL?.path, "/users/1/workspaces/new")
        XCTAssertTrue(model.sheetPresenter === after.root, "the sheet lands on the main screen")
    }

    /// A sheet is a flow of its own: a push from one of its pages (the
    /// bridge's default for a link to a page beneath) is its next page,
    /// loaded in place, never a screen pushed on the lane under it.
    func testAPushFromASheetIsItsNextPageInPlace() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.root.receive(["kind": "navigate", "href": "https://x.test/users/1/workspaces/new", "present": "sheet"])
        let sheet = model.sheet!
        sheet.receive(["kind": "navigate", "href": "https://x.test/users/1/workspaces/new/orgs/3", "present": "push"])
        XCTAssertEqual(sheet.requestedURL?.path, "/users/1/workspaces/new/orgs/3", "the sheet went on")
        XCTAssertTrue(model.sheet === sheet)
        XCTAssertTrue(model.lanes[0].path.isEmpty, "nothing pushed on the lane beneath")
    }

    /// A drawer opens only on a lane root in view; a pushed screen's edge
    /// swipe is the native pop. Escape and a dismiss close it first.
    func testTheDrawerOpensOnlyOnARootAndCloses() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false // a phone: a Mac's sidebar is its own version of this
        let tabs: [[String: Any]] = [
            ["id": "workspaces", "label": "Workspaces", "href": "https://x.test/users/1/workspaces",
             "root": "https://x.test/users/1/workspaces/5/threads", "active": true]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces/5/threads", "values": [:], "tabs": tabs, "header": NSNull()])
        let lane = model.lanes[0]
        model.root.receive(["kind": "navigate", "href": "https://x.test/users/1/workspaces/5/threads/9", "present": "push"])
        model.openDrawer(lane.id)
        XCTAssertNil(model.drawerLaneID, "not over a pushed screen")
        _ = model.dismissTop() // pops the push
        model.openDrawer(lane.id)
        XCTAssertEqual(model.drawerLaneID, lane.id)
        XCTAssertTrue(model.dismissTop(), "a dismiss closes the drawer first")
        XCTAssertNil(model.drawerLaneID)
        XCTAssertTrue(model.lanes[0].path.isEmpty, "and pops nothing")
    }

    /// A redirect inside one account (Tools' overview answering for its
    /// tab) never re-roots a lane.
    func testARedirectInsideOneAccountDoesNotReroot() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let tabs: [[String: Any]] = [
            ["id": "workspaces", "label": "Workspaces", "href": "https://x.test/users/1/workspaces", "active": true],
            ["id": "tools", "label": "Tools", "href": "https://x.test/users/1/tools", "active": false]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": tabs, "header": NSNull()])
        model.activateTab("tools")
        let tools = model.lanes.first(where: { $0.boundTab == "tools" })!.root
        tools.receive(["kind": "state", "url": "https://x.test/users/1/applications", "values": [:], "tabs": tabs, "header": NSNull()])
        let before = tools.requestedURL
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": tabs, "header": NSNull()])
        XCTAssertEqual(tools.requestedURL, before, "same account: left alone")
    }

    /// The place's mark reaches the screen as a picture or a lettered
    /// badge, and a header with none clears it.
    func testThePageReportsItsMark() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "mark", "text": "B", "bg": "rgb(29, 78, 216)", "fg": "rgb(255, 255, 255)"])
        XCTAssertEqual(model.root.mark?.text, "B")
        XCTAssertEqual(model.root.mark?.background, "rgb(29, 78, 216)")
        let png = "data:image/png;base64," + Data([137, 80, 78, 71]).base64EncodedString()
        model.root.receive(["kind": "mark", "image": png])
        XCTAssertEqual(model.root.mark?.image?.count, 4)
        model.root.receive(["kind": "mark"])
        XCTAssertNil(model.root.mark, "a header with no mark clears it")
    }

    func testCancellingAPendingLandingForgetsIt() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/workspace/launch")!, as: .sheet)
        let sheet = model.sheet!
        sheet.onEvent?(sheet, .state(state(url: "https://x.test/workspace/workspace's/9/chats", present: nil)))
        XCTAssertTrue(model.dismissTop(), "✕ while the landing loads still closes the sheet")
        XCTAssertNil(model.sheet)
        model.present(URL(string: "https://x.test/workspace/launch")!, as: .sheet)
        model.root.onEvent?(model.root, .state(state(url: "https://x.test/workspace/workspace's/9/chats", present: nil)))
        XCTAssertNotNil(model.sheet, "a later sheet is not closed by the old landing")
    }

    /// Source 2 (§3): a response that says `sheet` is presented over the
    /// screen that asked, before that screen paints it. The sign-in wall's
    /// redirect used to land in the main window and only then become a
    /// sheet.
    func testAResponseThatSaysSheetIsPresentedOverThePageNotPaintedInIt() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let root = model.root
        // A cold start: no document beneath, so the root keeps the load and
        // shows sign-in full screen, as a browser would.
        let signIn = URL(string: "https://x.test/workspaces/sign-in")!
        XCTAssertFalse(root.presentFromResponse!(.sheet, signIn))
        XCTAssertNil(model.sheet)
        // The root shows a page; the wall answers the next request with
        // the header (the screen records its document before it emits).
        root.state = state(url: "https://x.test/closed", present: nil)
        root.onEvent?(root, .state(root.state!))
        XCTAssertTrue(root.presentFromResponse!(.sheet, signIn), "the stack took it")
        XCTAssertEqual(model.sheet?.requestedURL, signIn)
        XCTAssertEqual(root.state?.url, "https://x.test/closed", "the root kept its page")
        // While a sheet is up, a second one is not stacked.
        XCTAssertFalse(root.presentFromResponse!(.sheet, signIn))
    }

    /// The screen in view takes the response whichever lane it is: the
    /// Account lane's root opening "Add another account" got the door
    /// inline, full screen and with no ✕, because only the MAIN lane's
    /// root was asked (2026-10-22).
    func testAnotherLanesRootTakesAResponseThatSaysSheet() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let tabs: [[String: Any]] = [
            ["id": "workspaces", "label": "Workspaces", "href": "https://x.test/users/1/workspaces", "active": true],
            ["id": "account", "label": "Account", "href": "https://x.test/accounts/users/1", "active": false]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": tabs, "header": NSNull()])
        model.activateTab("account")
        let account = model.lanes.first(where: { $0.boundTab == "account" })!.root
        account.receive(["kind": "state", "url": "https://x.test/accounts/users/1", "values": [:], "tabs": tabs, "header": NSNull()])
        let door = URL(string: "https://x.test/accounts/sign-in?add=1")!
        XCTAssertTrue(account.presentFromResponse!(.sheet, door), "the visible lane's root took it")
        XCTAssertEqual(model.sheet?.requestedURL, door)
        XCTAssertEqual(account.state?.url, "https://x.test/accounts/users/1", "the switcher kept its page")
    }

    /// A response that says `external` is content, not the application:
    /// it opens outside the shell and the screen keeps its page. On a
    /// cold start with nothing beneath it loads as the root, as any first
    /// document does.
    func testAResponseThatSaysExternalOpensOutsideAndTheScreenKeepsItsPage() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.configuration.externalLinks = .systemBrowser
        var opened: URL?
        model.configuration.openExternally = { opened = $0 }
        let root = model.root
        let home = URL(string: "https://x.test/home")!
        XCTAssertFalse(root.presentFromResponse!(.external, home), "a cold start's first document is the root")
        XCTAssertNil(opened)
        root.state = state(url: "https://x.test/workspaces", present: nil)
        XCTAssertTrue(root.presentFromResponse!(.external, home))
        XCTAssertEqual(opened, home, "handed to the browser")
        XCTAssertEqual(root.state?.url, "https://x.test/workspaces", "the root kept its page")
        XCTAssertNil(model.sheet)
    }

    /// A sheet lands on the screen it was presented over. The chat's
    /// settings sheet opens over a PUSHED chat; "Done" is a document that
    /// declares no sheet, and it must reload that chat, not the main root
    /// beneath the stack.
    func testASheetLandsOnTheScreenItWasPresentedOver() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/w/1/threads/9")!, as: .push)
        let chat = model.visible.path.last!
        model.present(URL(string: "https://x.test/w/1/threads/9/settings")!, as: .sheet)
        let sheet = model.sheet!
        sheet.onEvent?(sheet, .state(state(url: "https://x.test/w/1/threads/9", present: nil)))
        let landed = await eventually { chat.requestedURL?.path == "/w/1/threads/9" }
        XCTAssertTrue(landed, "the chat reloaded")
        XCTAssertNil(model.root.requestedURL, "the root was left alone")
        chat.onEvent?(chat, .state(state(url: "https://x.test/w/1/threads/9", present: nil)))
        XCTAssertNil(model.sheet, "gone once the chat has the landing")
    }

    /// The sheet's web view fetched the landing and holds its cookies; the
    /// root must not ask for the landing until the store has carried them
    /// over, or a closed target's gate answers.
    func testRootWaitsForTheCookieStoreBeforeLanding() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        var settled = false
        var loadedBeforeSettle = false
        model.configuration.settleCookies = {
            try? await Task.sleep(for: .milliseconds(150))
            loadedBeforeSettle = model.root.requestedURL != nil
            settled = true
        }
        model.present(URL(string: "https://x.test/sign-in")!, as: .sheet)
        let sheet = model.sheet!
        sheet.onEvent?(sheet, .state(state(url: "https://x.test/workspaces", present: nil)))
        let landed = await eventually { model.root.requestedURL?.path == "/workspaces" }
        XCTAssertTrue(landed)
        XCTAssertTrue(settled, "the store was settled")
        XCTAssertFalse(loadedBeforeSettle, "the root loaded only after the cookies settled")
    }
}

@MainActor
final class LoadFailureTests: XCTestCase {
    private func screen() -> ShellScreen {
        ShellScreen(origin: URL(string: "https://x.test")!)
    }

    func testOfflineCodesClassifyAsUnreachable() {
        let s = screen()
        s.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        XCTAssertEqual(s.loadFailure, .unreachable)
        s.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost))
        XCTAssertEqual(s.loadFailure, .unreachable)
    }

    func testTimeoutIsItsOwnShape() {
        let s = screen()
        s.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
        XCTAssertEqual(s.loadFailure, .timedOut)
    }

    func testCancellationIsNotAFailure() {
        let s = screen()
        s.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        XCTAssertNil(s.loadFailure, "policy denials and interceptions never show the offline card")
    }

    func testCommitOnOwnOriginClears() {
        let s = screen()
        s.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
        s.webView(s.webView, didCommit: nil)
        // The test web view has no URL → host comparison can't flag a
        // foreign host → treated as ours → cleared.
        XCTAssertNil(s.loadFailure)
    }

    func testRetryClearsAndReloadsTheIntent() {
        let s = screen()
        s.load(URL(string: "https://x.test/workspace")!)
        s.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        s.retry()
        XCTAssertNil(s.loadFailure)
        XCTAssertEqual(s.requestedURL?.path, "/workspace")
    }
}

/// The server's side of this contract is the app's own test of what it emits
/// (the `{tab, icon}` table). Every semantic name it emits must map to a
/// real symbol here — an unmapped name degrades to a plain circle, which
/// is exactly how two tabs shipped without a glyph.
final class IconMapTests: XCTestCase {
    func testEveryServerEmittedIconMapsToASymbol() {
        for name in ["bubble", "brain", "sparkles", "clock", "link", "gear"] {
            XCTAssertNotEqual(ShellIconMap.symbol(for: name), "circle", "unmapped icon: \(name)")
        }
    }

    func testUnknownIconDegradesToACircle() {
        XCTAssertEqual(ShellIconMap.symbol(for: "hexagon-of-doom"), "circle")
        XCTAssertEqual(ShellIconMap.symbol(for: nil), "circle")
    }

    /// A name the map does not know but the system has as an SF Symbol is
    /// that symbol, so a server can ask for one by its real name.
    func testAnUnmappedSystemSymbolNameIsThatSymbol() {
        XCTAssertEqual(ShellIconMap.symbol(for: "folder"), "folder")
        XCTAssertEqual(ShellIconMap.symbol(for: "person.2"), "person.2")
        XCTAssertEqual(ShellIconMap.symbol(for: ""), "circle")
    }

    /// The map wins over a symbol of the same name: old names keep their glyph.
    func testTheMapStillWinsOverASymbolOfTheSameName() {
        XCTAssertEqual(ShellIconMap.symbol(for: "gear"), "gearshape")
        XCTAssertEqual(ShellIconMap.symbol(for: "bubble"), "bubble.left.and.bubble.right")
        XCTAssertEqual(ShellIconMap.symbol(for: "menu"), "ellipsis")
    }
}


/// The header is read two ways (design doc §5): the page's own phone
/// header is the declaration native draws its nav bar from.
@MainActor
final class HeaderTests: XCTestCase {
    func testAStateCarriesTheHeaderThePageDeclares() throws {
        let json = """
        {"url":"https://x.test/users/1/workspaces/2/threads","values":{},"tabs":[],
         "header":{"title":"Ada's agent","subtitle":"Running",
                   "items":[{"id":"back","label":"Back to Workspaces","icon":"back","href":"/users/1/workspaces"},
                            {"id":"menu","label":"Menu","icon":"menu","href":"/users/1/workspaces/2/menu"}]}}
        """
        let state = try JSONDecoder().decode(ShellState.self, from: Data(json.utf8))
        XCTAssertEqual(state.header?.title, "Ada's agent")
        XCTAssertEqual(state.header?.subtitle, "Running")
        XCTAssertEqual(state.header?.back?.href, "/users/1/workspaces")
        XCTAssertEqual(state.header?.trailing.map(\.id), ["menu"], "the way back is not a trailing item")
    }

    /// An old app meets a server that declares no header, and a new app an
    /// old server: both decode, the bar simply stays as it was.
    func testAStateWithoutAHeaderStillDecodes() throws {
        let json = #"{"url":"https://x.test/home","values":{},"tabs":[]}"#
        let state = try JSONDecoder().decode(ShellState.self, from: Data(json.utf8))
        XCTAssertNil(state.header)
    }

    /// Leaving a section (‹ from a workspace to the hub) is a main-root
    /// document with no tabs. The lanes were that section's tab pages;
    /// kept, the next workspace's Memory tab would have shown this one's.
    func testLeavingASectionDropsItsLanes() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let root = model.root
        let tabs = [
            ShellTab(id: "threads", label: "Chats", icon: "bubble", href: "/w/1/threads", active: true),
            ShellTab(id: "memory", label: "Memory", icon: "brain", href: "/w/1/memories", active: false),
        ]
        root.state = ShellState(url: "https://x.test/w/1/threads", tabs: tabs)
        root.onEvent?(root, .state(root.state!))
        model.activateTab("memory")
        XCTAssertEqual(model.lanes.count, 2, "Memory got its own lane")
        // Leave from the Memory lane: it is the one that shows the hub now.
        let memory = model.visible.root
        XCTAssertFalse(memory === root)
        memory.state = ShellState(url: "https://x.test/workspaces", tabs: [])
        memory.onEvent?(memory, .state(memory.state!))
        XCTAssertEqual(model.lanes.count, 1, "only the lane that left survives the hub")
        XCTAssertTrue(model.visible.root === memory)
        XCTAssertTrue(model.root === memory, "and it is the main lane now")
    }
}

/// The shell's face is one setting (ShellConfiguration.fontFamily):
/// named, every text style comes out in it at the style's size and the
/// asked weight; unnamed, the system's. The app registers the file; the
/// package only names the family.
final class ShellFontTests: XCTestCase {
    func testNamedFamilyIsEveryStyle() {
        var c = ShellConfiguration()
        c.fontFamily = "Libre Franklin"
        XCTAssertEqual(
            c.font(.headline, weight: .semibold),
            Font.custom("Libre Franklin", size: 17, relativeTo: .headline).weight(.semibold))
        XCTAssertEqual(
            c.font(.caption),
            Font.custom("Libre Franklin", size: 12, relativeTo: .caption).weight(.regular))
        XCTAssertEqual(
            c.font(size: 10, weight: .medium, relativeTo: .caption2),
            Font.custom("Libre Franklin", size: 10, relativeTo: .caption2).weight(.medium))
    }

    func testNoFamilyIsTheSystemFace() {
        let c = ShellConfiguration()
        XCTAssertEqual(c.font(.headline, weight: .semibold), Font.system(.headline).weight(.semibold))
        XCTAssertEqual(c.font(.body, weight: .medium), Font.system(.body).weight(.medium))
    }
}

/// On a wide window a link to a row of the page's own sidebar stays in
/// place. The sidebar is declared with `data-shell-sidebar`; GBrain's
/// `#facet-rail` id is read too, forever (a name on the wire is forever).
final class SidebarDeclarationTests: XCTestCase {
    func testTheBridgeReadsTheSidebarAttributeAndTheLegacyId() {
        let source = ShellBridge.source(queries: [:])
        XCTAssertTrue(source.contains(#"querySelectorAll("[data-shell-sidebar] a[href], #facet-rail a[href]")"#))
    }
}

/// The shell's mark on a document is there from its first byte, not one
/// round trip after it ends: a full load under a native bar never shows
/// the page's own header first.
@MainActor
final class DocumentMarkTests: XCTestCase {
    func testTheMarkIsAUserScriptAtDocumentStart() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        let scripts = screen.webView.configuration.userContentController.userScripts
        let mark = scripts.first { $0.source.contains("shell-native") }
        XCTAssertNotNil(mark, "the document is marked by a user script")
        XCTAssertEqual(mark?.injectionTime, .atDocumentStart)
        XCTAssertTrue(mark?.source.hasSuffix(ShellScreen.markScript) ?? false)
        #if os(macOS)
        // A Mac's window is never phone-shaped, at any width.
        XCTAssertTrue(mark?.source.hasPrefix("window.__lvShellAlwaysWide = true;") ?? false)
        #endif
    }
}

/// Loading is the shell's to show (design doc §7): the page's own round
/// trips reach it through the bridge, document loads it sees itself, and
/// one indicator in the bar covers both. Sleep and wake reach every
/// screen alive.
@MainActor
final class LoadingAndWakeTests: XCTestCase {
    /// The lifecycle is heard from the document's start: a page's deferred
    /// scripts begin its first connection before the document's end, where
    /// the bridge is added, and a start listened for from there went
    /// unheard (a page still connecting read as drawn). The bridge says
    /// what the page declares once a round trip stops, and nothing of the
    /// lifecycle itself, which would be said twice.
    func testThePagesLoadingLifecycleIsHeardFromTheDocumentsStart() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        let atStart = screen.webView.configuration.userContentController.userScripts
            .filter { $0.injectionTime == .atDocumentStart }.map(\.source).joined()
        XCTAssertTrue(atStart.contains("phx:page-loading-start"))
        XCTAssertTrue(atStart.contains("phx:page-loading-stop"))
        let bridge = ShellBridge.source(queries: [:])
        XCTAssertFalse(bridge.contains("phx:page-loading-start"))
        XCTAssertFalse(bridge.contains(#"kind: "loading""#), "said once, from the start")
        XCTAssertTrue(bridge.contains("phx:page-loading-stop"), "a round trip that stops is followed by a report")
    }

    func testRepeatedDeclarationsLeaveTheWindowStillButAcknowledgeANewDocument() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        defer { model.stop() }
        let screen = model.root
        var report: [String: Any] = ["kind": "state", "url": hubTabs[0]["href"]!,
                                     "values": [:], "tabs": hubTabs, "height": 600]
        screen.receive(report)
        XCTAssertTrue(screen.acked)
        var changes = 0
        let page = screen.objectWillChange.sink { changes += 1 }
        let window = model.objectWillChange.sink { changes += 1 }
        defer { page.cancel(); window.cancel() }
        for _ in 0..<20 { screen.receive(report) }
        XCTAssertEqual(changes, 0)
        report["height"] = 700
        screen.receive(report)
        XCTAssertEqual(screen.state?.height, 700)
        XCTAssertGreaterThan(changes, 0)
        screen.webView(screen.webView, didStartProvisionalNavigation: nil)
        screen.webView(screen.webView, didCommit: nil)
        XCTAssertFalse(screen.acked)
        screen.receive(report)
        XCTAssertTrue(screen.acked)
        XCTAssertTrue(screen.settled)
    }

    /// A page's first connection redraws it, and the bar is drawn from what
    /// it declares then: a screen is not settled while a round trip runs,
    /// nor after it until the page has reported again.
    func testAScreenIsNotSettledUntilThePageReportsAfterItsRoundTrip() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        let state: [String: Any] = ["kind": "state", "url": "https://x.test/", "values": [:], "tabs": [], "header": NSNull()]
        screen.webView(screen.webView, didStartProvisionalNavigation: nil)
        screen.webView(screen.webView, didCommit: nil)
        XCTAssertFalse(screen.settled, "nothing reported")
        screen.receive(["kind": "loading", "on": true, "reason": "initial"])
        screen.receive(state)
        screen.webView(screen.webView, didFinish: nil)
        XCTAssertFalse(screen.settled, "its first connection is on its way")
        screen.receive(["kind": "loading", "on": false])
        XCTAssertFalse(screen.settled, "connected, and not yet said what it declares now")
        screen.receive(state)
        XCTAssertTrue(screen.settled)
        // A page with no lifecycle is settled by its report alone.
        let plain = ShellScreen(origin: URL(string: "https://x.test")!)
        plain.webView(plain.webView, didStartProvisionalNavigation: nil)
        plain.webView(plain.webView, didCommit: nil)
        plain.receive(state)
        plain.webView(plain.webView, didFinish: nil)
        XCTAssertTrue(plain.settled)
    }

    /// A lane is held out of view until its root's first page has drawn:
    /// the bar and the room it takes are made from what the page declares,
    /// and shown from the first byte each step was a frame on screen. A
    /// root that was never asked to load holds nothing back, one that
    /// failed shows its failure at once, and a root that has arrived stays
    /// in view when it loads another page in its place.
    func testALaneIsNotShownUntilItsRootsFirstPageHasDrawn() async {
        let limit = ShellStackModel.arrivalLimit
        ShellStackModel.arrivalLimit = .seconds(30)
        defer { ShellStackModel.arrivalLimit = limit }
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let root = model.root
        XCTAssertFalse(model.veils(model.lanes[0]), "nothing asked for: nothing to wait for")
        root.load(URL(string: "https://x.test/")!)
        XCTAssertTrue(model.veils(model.lanes[0]))
        root.webView(root.webView, didStartProvisionalNavigation: nil)
        root.webView(root.webView, didCommit: nil)
        root.receive(["kind": "state", "url": "https://x.test/", "values": [:], "tabs": [], "header": NSNull()])
        root.webView(root.webView, didFinish: nil)
        let shown = await eventually(.seconds(5)) { !model.veils(model.lanes[0]) }
        XCTAssertTrue(shown)
        XCTAssertTrue(root.arrived)
        // Another page in its place: seen loading, as before.
        root.webView(root.webView, didStartProvisionalNavigation: nil)
        XCTAssertFalse(model.veils(model.lanes[0]))
        model.stop()
    }

    func testReadyRootDoesNotWaitForASidebarThatHasNotCommitted() async {
        let origin = URL(string: "https://x.test")!
        let model = ShellStackModel(origin: origin)
        defer { model.stop() }
        model.wideLayout = true
        let root = model.root
        root.load(origin)
        root.webView(root.webView, didStartProvisionalNavigation: nil)
        root.webView(root.webView, didCommit: nil)
        root.receive(["kind": "state", "url": origin.absoluteString, "values": [:], "tabs": [], "header": NSNull()])
        root.webView(root.webView, didFinish: nil)
        let ready = await eventually { root.arrived }
        XCTAssertTrue(ready)
        // Declare the split now so the assertions run before WebKit
        // can report a response or failure for the new sidebar.
        root.receive(["kind": "state", "url": origin.absoluteString, "values": [:], "tabs": [],
                      "header": NSNull(), "panes": ["sidebar": "/list"]])
        let lane = model.lanes[0]
        XCTAssertTrue(model.splits(lane))
        XCTAssertEqual(lane.drawer?.arrived, false)
        XCTAssertFalse(model.veils(lane))
        XCTAssertFalse(model.awaitsPane(lane))
    }

    /// A split prepared before a root load still tracks its sidebar.
    func testPreparedSplitTracksSidebarUntilItArrives() async {
        let limit = ShellStackModel.arrivalLimit
        ShellStackModel.arrivalLimit = .seconds(30)
        defer { ShellStackModel.arrivalLimit = limit }
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        XCTAssertFalse(model.awaitsPane(model.lanes[0]), "no sidebar named: nothing to wait for")
        model.root.receive(["kind": "state", "url": "https://x.test/", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "/list"]])
        guard let pane = model.lanes[0].drawer else { return XCTFail("the sidebar is made when the root names it") }
        XCTAssertTrue(model.awaitsPane(model.lanes[0]))
        pane.webView(pane.webView, didStartProvisionalNavigation: nil)
        pane.webView(pane.webView, didCommit: nil)
        pane.receive(["kind": "state", "url": "https://x.test/list", "values": [:], "tabs": [], "header": NSNull()])
        pane.webView(pane.webView, didFinish: nil)
        let shown = await eventually(.seconds(5)) { !model.awaitsPane(model.lanes[0]) }
        XCTAssertTrue(shown)
        model.wideLayout = false
        XCTAssertFalse(model.awaitsPane(model.lanes[0]), "a drawer is out of view: never waited for")
        model.stop()
    }

    func testFirstReportBoundsTheWaitAndCanRecoverBeforeFinish() async {
        let url = URL(string: "https://x.test/")!
        let screen = ShellScreen(origin: url)
        defer { screen.stop() }
        screen.webView.navigationDelegate = nil
        screen.firstReportLimit = .milliseconds(30)
        screen.load(url)
        screen.webView(screen.webView, didStartProvisionalNavigation: nil)
        screen.webView(screen.webView, didCommit: nil)
        let expired = await eventually { screen.loadFailure == .timedOut }
        XCTAssertTrue(expired)
        screen.receive(["kind": "state", "url": url.absoluteString, "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertNil(screen.loadFailure)
        XCTAssertTrue(screen.settled)
        XCTAssertTrue(screen.loading)
    }

    func testFailedLandingRevealsRetry() async {
        let url = URL(string: "https://x.test/")!
        var configuration = ShellConfiguration()
        configuration.settleCookies = {}
        let model = ShellStackModel(origin: url, configuration: configuration)
        defer { model.stop() }
        model.root.webView.navigationDelegate = nil
        model.configureScreen = { $0.webView.navigationDelegate = nil }
        model.present(url.appendingPathComponent("form"), as: .sheet)
        model.sheet?.receive(["kind": "state", "url": "https://x.test/result", "values": [:],
                              "tabs": [], "header": NSNull()])
        let started = await eventually { model.root.requestedURL?.path == "/result" }
        XCTAssertTrue(started)
        XCTAssertTrue(model.sheetConcealed)
        model.root.classify(URLError(.timedOut))
        let revealed = await eventually { model.sheet == nil }
        XCTAssertTrue(revealed)
        XCTAssertEqual(model.root.loadFailure, .timedOut)
    }

    func testARootThatFailsShowsItsFailureAtOnce() async {
        let limit = ShellStackModel.arrivalLimit
        ShellStackModel.arrivalLimit = .seconds(30)
        defer { ShellStackModel.arrivalLimit = limit }
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.load(URL(string: "https://x.test/")!)
        XCTAssertFalse(screen.arrived)
        screen.classify(URLError(.cannotConnectToHost))
        let shown = await eventually(.seconds(5)) { screen.arrived }
        XCTAssertTrue(shown, "the failure's card is not held back")
        screen.stop()
        // A load given up (its response was presented elsewhere) is not
        // waited for either.
        let given = ShellScreen(origin: URL(string: "https://x.test")!)
        given.load(URL(string: "https://x.test/")!)
        given.classify(URLError(.cancelled))
        let letGo = await eventually(.seconds(5)) { given.arrived }
        XCTAssertTrue(letGo)
        given.stop()
        // Tried again, the screen that showed only its failure waits for
        // its first page as a new one does.
        let again = ShellScreen(origin: URL(string: "https://x.test")!)
        again.load(URL(string: "https://x.test/")!)
        again.classify(URLError(.cannotConnectToHost))
        _ = await eventually(.seconds(5)) { again.arrived }
        again.retry()
        XCTAssertFalse(again.arrived)
        again.stop()
    }

    /// A page that never connects is shown as it stands after the limit.
    func testAPageThatNeverSettlesIsShownAfterTheLimit() async {
        let limit = ShellStackModel.arrivalLimit
        ShellStackModel.arrivalLimit = .milliseconds(60)
        defer { ShellStackModel.arrivalLimit = limit }
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.load(URL(string: "https://x.test/")!)
        screen.webView(screen.webView, didStartProvisionalNavigation: nil)
        screen.webView(screen.webView, didCommit: nil)
        screen.receive(["kind": "loading", "on": true, "reason": "initial"])
        let shown = await eventually(.seconds(5)) { screen.arrived }
        XCTAssertTrue(shown)
        screen.stop()
    }

    func testAPagesRoundTripTurnsLoadingOnAndOff() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        XCTAssertFalse(screen.loading)
        screen.receive(["kind": "loading", "on": true])
        XCTAssertTrue(screen.loading)
        screen.receive(["kind": "loading", "on": false])
        XCTAssertFalse(screen.loading)
    }

    /// Until the page has spoken for its heading, the bar holds its title
    /// (a title shown for a frame and then hidden under the heading was a
    /// flash on every load). A page without one says so.
    func testTheBarWaitsForThePagesWordOnItsHeading() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        XCTAssertFalse(screen.headingKnown)
        screen.receive(["kind": "heading", "visible": true, "text": "Connectors"])
        XCTAssertTrue(screen.headingKnown)
        XCTAssertTrue(screen.headingVisible)
        let bare = ShellScreen(origin: URL(string: "https://x.test")!)
        bare.receive(["kind": "heading", "visible": false])
        XCTAssertTrue(bare.headingKnown, "a page with no heading has spoken too")
        XCTAssertFalse(bare.headingVisible)
    }

    /// A dropped socket is a round trip like any other: loading until the
    /// page is back. The page's own UI words the reconnect (#76); an app
    /// reads `reconnecting` to look for another way to its server.
    func testADroppedSocketIsLoadingUntilThePageIsBack() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.receive(["kind": "loading", "on": true, "reason": "error"])
        XCTAssertTrue(screen.loading)
        XCTAssertTrue(screen.reconnecting)
        screen.receive(["kind": "loading", "on": false])
        XCTAssertFalse(screen.loading)
        XCTAssertFalse(screen.reconnecting)
        screen.receive(["kind": "loading", "on": true, "reason": "redirect"])
        XCTAssertFalse(screen.reconnecting, "only a dropped socket is reconnecting")
    }

    func testEveryScreenAliveIsReachedOnWake() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let pushed = ShellScreen(origin: URL(string: "https://x.test")!)
        model.lanes[0].path.append(pushed)
        XCTAssertEqual(model.allScreens.count, 2)
        XCTAssertTrue(model.allScreens.contains { $0 === pushed })
    }
}

/// Compatibility (design doc): the app says its build, the server says the
/// oldest it serves, and the comparison is one rule, tolerant of a server
/// that draws no line.
final class CompatibilityTests: XCTestCase {
    func testTheBuildRidesTheUserAgent() {
        var c = ShellConfiguration()
        c.build = 14
        XCTAssertEqual(c.userAgentSuffix, "Hyperkit/14", "the default names the framework")
        c.userAgentProduct = "MyAppShell"
        XCTAssertEqual(c.userAgentSuffix, "MyAppShell/14")
    }

    /// An iPad's web view says `Macintosh`: the word after the build is
    /// how a server knows the tablet (and still reads the build).
    func testAnIPadSaysItIsOne() {
        XCTAssertEqual(ShellConfiguration.userAgentSuffix(product: "MyAppShell", build: 14, pad: true), "MyAppShell/14 iPad")
        XCTAssertEqual(ShellConfiguration.userAgentSuffix(product: "MyAppShell", build: 14, pad: false), "MyAppShell/14")
    }

    func testBelowTheLineIsOutdatedAndNoLineServesEveryone() {
        XCTAssertTrue(ShellConfiguration.outdated(build: 11, minimum: 12))
        XCTAssertFalse(ShellConfiguration.outdated(build: 12, minimum: 12))
        XCTAssertFalse(ShellConfiguration.outdated(build: 11, minimum: nil), "an older server")
        XCTAssertFalse(ShellConfiguration.outdated(build: 11, minimum: 0), "zero serves every build")
        XCTAssertFalse(ShellConfiguration.outdated(build: 0, minimum: 0), "a Debug build says nothing")
    }
}

/// A snapshot from an older or newer bridge decodes with what it has
/// (design doc §9); the menu role draws ⋯, the platform's picture for one.
final class SnapshotToleranceTests: XCTestCase {
    func testASnapshotWithoutHeaderOrTabsDecodes() throws {
        let json = """
        {"url":"https://x/","values":{}}
        """.data(using: .utf8)!
        let state = try JSONDecoder().decode(ShellState.self, from: json)
        XCTAssertTrue(state.tabs.isEmpty)
        XCTAssertNil(state.header)
    }

    func testTheMenuRoleIsDots() {
        XCTAssertEqual(ShellIconMap.symbol(for: "menu"), "ellipsis")
    }
}

/// A cold start resumes where the person was (design doc §5): the visible
/// screen's URL is remembered on every state, same origin only, and a
/// sheet is a flow mid-way, not a place.
@MainActor
final class ResumeWhereYouWereTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "HyperkitTests.resume.\(UUID().uuidString)")!
        d.removePersistentDomain(forName: "HyperkitTests.resume")
        return d
    }

    func testARootWithNoTabsIsNotAPlace() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.defaults = freshDefaults()
        model.defaults.set("https://x.test/users/2/workspaces", forKey: ShellStackModel.rememberedURLKey)
        // A flow's landing loaded into the root (a door), or the sign-in wall.
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/orgs/3/workspaces/new", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertEqual(model.launchURL.absoluteString, "https://x.test/users/2/workspaces")
    }

    func testTheVisibleScreensURLIsRememberedAndLoadedNextTime() {
        let origin = URL(string: "https://x.test")!
        let defaults = freshDefaults()
        let model = ShellStackModel(origin: origin)
        model.defaults = defaults
        XCTAssertEqual(model.launchURL, origin, "nothing remembered yet")

        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        let next = ShellStackModel(origin: origin)
        next.defaults = defaults
        XCTAssertEqual(next.launchURL.absoluteString, "https://x.test/users/2/workspaces")
    }

    func testAnotherOriginsMemoryAndASheetAreNotPlaces() {
        let defaults = freshDefaults()
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.defaults = defaults
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])

        let elsewhere = ShellStackModel(origin: URL(string: "http://localhost:4000")!)
        elsewhere.defaults = defaults
        XCTAssertEqual(elsewhere.launchURL.absoluteString, "http://localhost:4000", "a dev build pointed elsewhere starts at its root")

        let sheet = ShellScreen(origin: URL(string: "https://x.test")!)
        model.sheet = sheet
        sheet.receive(["kind": "state", "url": "https://x.test/sign-in", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertEqual(model.launchURL.absoluteString, "https://x.test/users/2/workspaces", "a sheet's page is not remembered")
    }
}

/// The bar folds while a person reads (the page says which way it
/// scrolls) and unfolds on the way back up; a launch restores the root
/// and the screen pushed over it.
@MainActor
final class BarAndResumeTests: XCTestCase {
    func testScrollingDownFoldsTheBarAndUpUnfoldsIt() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false // a phone's bar
        XCTAssertFalse(model.barMinimized)
        model.root.receive(["kind": "scroll", "down": true])
        XCTAssertTrue(model.barMinimized)
        model.root.receive(["kind": "scroll", "down": false])
        XCTAssertFalse(model.barMinimized)
    }

    /// A wide window has no bar to fold: scrolling changes nothing in it
    /// (folding anyway redrew the window, and its inspector jumped).
    func testAWideWindowIgnoresScrolling() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        model.root.receive(["kind": "scroll", "down": true])
        XCTAssertFalse(model.barMinimized)
    }

    /// A fold belongs to the page that was scrolled: a new document on the
    /// screen in view, or another lane, starts with the bar whole (after an
    /// account switch the bar sat folded on a page nobody had scrolled).
    func testANewDocumentOrAnotherLaneUnfoldsTheBar() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false // a phone's bar
        model.root.receive(["kind": "state", "url": "https://x.test/users/1/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.root.receive(["kind": "scroll", "down": true])
        XCTAssertTrue(model.barMinimized)
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        XCTAssertFalse(model.barMinimized, "a new document on the visible screen unfolds the bar")

        model.root.receive(["kind": "scroll", "down": true])
        XCTAssertTrue(model.barMinimized)
        model.activateTab("tools")
        XCTAssertFalse(model.barMinimized, "another lane starts with the bar whole")
    }

    func testTheScreenPushedOverTheRootIsRememberedAndPushedAgain() {
        let origin = URL(string: "https://x.test")!
        let defaults = UserDefaults(suiteName: "HyperkitTests.resume2.\(UUID().uuidString)")!
        let model = ShellStackModel(origin: origin)
        model.defaults = defaults
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.root.receive(["kind": "navigate", "href": "https://x.test/users/2/workspaces/7/threads", "present": "push"])
        let pushed = model.lanes[0].path.last!
        pushed.receive(["kind": "state", "url": "https://x.test/users/2/workspaces/7/threads", "values": [:], "tabs": [], "header": NSNull()])

        let next = ShellStackModel(origin: origin)
        next.defaults = defaults
        XCTAssertEqual(next.launchURL.absoluteString, "https://x.test/users/2/workspaces")
        XCTAssertEqual(next.launchPushURL?.absoluteString, "https://x.test/users/2/workspaces/7/threads")
        next.start()
        XCTAssertEqual(next.lanes[0].path.count, 1, "the workspace is pushed over the list again")
    }
}

/// A cold start opens where the app was left: the visible lane's root and
/// up to three screens pushed over it. A saved place that no longer
/// answers is dropped and forgotten; a page that turns out to be one lower
/// in the stack collapses onto it.
@MainActor
final class RestoredPlaceTests: XCTestCase {
    private let origin = URL(string: "https://x.test")!
    private func st(_ url: String, tabs: [[String: Any]] = []) -> [String: Any] {
        ["kind": "state", "url": url, "values": [:], "tabs": tabs, "header": NSNull()]
    }
    private func model(_ defaults: UserDefaults) -> ShellStackModel {
        let m = ShellStackModel(origin: origin)
        m.defaults = defaults
        return m
    }
    private func fresh() -> UserDefaults { UserDefaults(suiteName: "HyperkitTests.place.\(UUID().uuidString)")! }

    func testAPlaceIsCarriedToAnotherAddressOfTheSameServer() {
        let d = fresh()
        d.set("https://x.test/agents", forKey: ShellStackModel.rememberedURLKey)
        d.set(["https://x.test/agents/2?tab=a", "https://other.test/agents/3"], forKey: ShellStackModel.rememberedPathKey)
        ShellStackModel.movePlace(in: d, from: URL(string: "https://x.test")!, to: URL(string: "https://10.0.0.5:4040")!)
        XCTAssertEqual(d.string(forKey: ShellStackModel.rememberedURLKey), "https://10.0.0.5:4040/agents")
        // Only what was at the old address moves.
        XCTAssertEqual(d.stringArray(forKey: ShellStackModel.rememberedPathKey),
                       ["https://10.0.0.5:4040/agents/2?tab=a", "https://other.test/agents/3"])
    }

    func testTheTopThreePushedScreensAreSavedAndPushedAgainTopFirst() {
        let d = fresh()
        let m = model(d)
        m.root.receive(st("https://x.test/agents", tabs: hubTabs))
        for n in 1...4 {
            m.present(URL(string: "https://x.test/agents/\(n)")!, as: .push)
            m.visible.path.last!.receive(st("https://x.test/agents/\(n)"))
        }
        XCTAssertEqual(d.stringArray(forKey: ShellStackModel.rememberedPathKey),
                       ["https://x.test/agents/2", "https://x.test/agents/3", "https://x.test/agents/4"])
        let next = model(d)
        next.start()
        XCTAssertEqual(next.root.requestedURL?.path, "/agents")
        XCTAssertEqual(next.lanes[0].path.map { $0.requestedURL!.path }, ["/agents/2", "/agents/3", "/agents/4"])
        XCTAssertTrue(next.lanes[0].path.allSatisfy(\.restoring), "each is a restore until its page commits")
        XCTAssertTrue(next.root.restoring, "the saved root is a restore too; the origin is not")
    }

    func testAPlaceSavedByAnOlderBuildIsReadAndReplaced() {
        let d = fresh()
        d.set("https://x.test/agents/9", forKey: ShellStackModel.rememberedTopKey)
        let m = model(d)
        XCTAssertEqual(m.launchPath.map(\.path), ["/agents/9"])
        m.start()
        m.rememberPath()
        XCTAssertNil(d.string(forKey: ShellStackModel.rememberedTopKey))
        XCTAssertEqual(d.stringArray(forKey: ShellStackModel.rememberedPathKey), ["https://x.test/agents/9"])
    }

    func testARestoredScreenThatNoLongerAnswersIsDroppedAndForgotten() {
        let d = fresh()
        d.set(["https://x.test/agents/1", "https://x.test/agents/1/gone"], forKey: ShellStackModel.rememberedPathKey)
        let m = model(d)
        m.start()
        let gone = m.lanes[0].path[1]
        XCTAssertEqual(gone.restoreFailed?(gone, URL(string: "https://x.test/agents/1/gone")), true, "taken: its error page is not shown")
        XCTAssertEqual(m.lanes[0].path.map { $0.requestedURL!.path }, ["/agents/1"], "the screen beneath shows")
        XCTAssertEqual(d.stringArray(forKey: ShellStackModel.rememberedPathKey), ["https://x.test/agents/1"],
                       "the next launch does not try it again")
    }

    func testARestoredRootThatNoLongerAnswersFallsBackToTheOrigin() async {
        let d = fresh()
        d.set("https://x.test/workspaces/7", forKey: ShellStackModel.rememberedURLKey)
        let m = model(d)
        m.start()
        XCTAssertTrue(m.root.restoring)
        XCTAssertEqual(m.root.restoreFailed?(m.root, URL(string: "https://x.test/workspaces/7")), true)
        XCTAssertNil(d.string(forKey: ShellStackModel.rememberedURLKey))
        let atOrigin = await eventually { m.root.requestedURL == self.origin }
        XCTAssertTrue(atOrigin)
        XCTAssertEqual(m.root.restoreFailed?(m.root, self.origin), false, "the origin's own error is an ordinary one")
    }

    func testAPlainLoadIsNotARestore() {
        let screen = ShellScreen(origin: origin)
        screen.restore(URL(string: "https://x.test/a")!)
        XCTAssertTrue(screen.restoring)
        screen.load(URL(string: "https://x.test/b")!)
        XCTAssertFalse(screen.restoring)
    }

    func testAFailureOfTheNetworkKeepsThePlace() {
        XCTAssertTrue(ShellScreen.isNetworkFailure(URLError(.notConnectedToInternet)))
        XCTAssertTrue(ShellScreen.isNetworkFailure(URLError(.timedOut)))
        XCTAssertFalse(ShellScreen.isNetworkFailure(URLError(.badServerResponse)))
        XCTAssertFalse(ShellScreen.isNetworkFailure(URLError(.serverCertificateUntrusted)))
    }

    func testARedirectToTheRootCollapsesTheStackToTheRoot() {
        let d = fresh()
        d.set(["https://x.test/agents/9"], forKey: ShellStackModel.rememberedPathKey)
        let m = model(d)
        m.start()
        m.root.receive(st("https://x.test/"))
        m.lanes[0].path[0].receive(st("https://x.test/"))
        XCTAssertTrue(m.lanes[0].path.isEmpty, "never the root pushed over the root")
        XCTAssertNil(d.stringArray(forKey: ShellStackModel.rememberedPathKey))
    }

    func testARedirectElsewhereIsFollowedAndKept() {
        let d = fresh()
        d.set(["https://x.test/agents/9"], forKey: ShellStackModel.rememberedPathKey)
        let m = model(d)
        m.start()
        m.lanes[0].path[0].receive(st("https://x.test/agents/9-renamed"))
        XCTAssertEqual(m.lanes[0].path.count, 1)
        XCTAssertEqual(d.stringArray(forKey: ShellStackModel.rememberedPathKey), ["https://x.test/agents/9-renamed"])
    }

    func testALiveViewThatNavigatesToAPageLowerInTheStackPopsToIt() {
        let m = model(fresh())
        m.root.receive(st("https://x.test/", tabs: hubTabs))
        m.present(URL(string: "https://x.test/agents")!, as: .push)
        m.visible.path[0].receive(st("https://x.test/agents"))
        m.present(URL(string: "https://x.test/agents/9")!, as: .push)
        let record = m.visible.path[1]
        record.receive(st("https://x.test/agents/9"))
        // The record is gone: its LiveView mounts and push_navigates to the list.
        record.receive(st("https://x.test/agents"))
        XCTAssertEqual(m.visible.path.map { $0.requestedURL!.path }, ["/agents"], "back on the list, not the list over the list")
    }
}

/// The bar holds however many tabs a document declares, and never asks for
/// more width than the screen has: four tabs at a fixed 100pt made a bar
/// wider than most phones, and it pushed the whole screen off the edge.
final class BarFitsTests: XCTestCase {
    private let gutter: CGFloat = 32 // 16pt either side, as the stack pads it

    func testThreeTabsKeepTheirRoomOnEveryPhone() {
        for phone: CGFloat in [375, 390, 393, 402, 440] {
            XCTAssertEqual(GlassTabBar.slot(tabs: 3, available: phone - gutter), GlassTabBar.slot(tabs: 3, available: nil), "\(phone)pt")
        }
    }

    func testNoNumberOfTabsIsWiderThanTheScreen() {
        for phone: CGFloat in [320, 375, 390, 393, 402, 440] {
            for count in 1...6 {
                let slot = GlassTabBar.slot(tabs: count, available: phone - gutter)
                XCTAssertLessThanOrEqual(CGFloat(count) * slot + 10, phone - gutter, "\(count) tabs, \(phone)pt")
                XCTAssertGreaterThanOrEqual(slot, 44, "\(count) tabs, \(phone)pt: too small to tap")
            }
        }
    }

    func testABarComposedByHandKeepsItsNaturalWidth() {
        XCTAssertEqual(GlassTabBar.slot(tabs: 4, available: nil), GlassTabBar.slot(tabs: 1, available: nil))
    }
}

/// A screen that leaves the stack is freed, with its web view and the
/// page's live connection. A closure the stack hung on each screen held
/// the screen itself, so every pushed page and every sheet lived until the
/// app quit.
@MainActor
final class ScreenLifetimeTests: XCTestCase {
    func testAPoppedScreenIsFreed() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/workspace/chats/9")!, as: .push)
        weak var pushed = model.lanes[0].path.last
        XCTAssertNotNil(pushed, "the push made a screen")
        model.lanes[0].path.removeAll()
        model.pathDidChange(model.lanes[0].id)
        let freed = await eventually { pushed == nil }
        XCTAssertTrue(freed, "nothing holds a screen the stack let go of")
    }

    func testAClosedSheetIsFreed() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.present(URL(string: "https://x.test/sign-in")!, as: .sheet)
        weak var sheet = model.sheet
        XCTAssertNotNil(sheet, "the sheet is up")
        _ = model.dismissTop()
        let freed = await eventually { sheet == nil }
        XCTAssertTrue(freed, "nothing holds a sheet that closed")
    }
}

/// The bridge itself, run: a document loaded into a real web view at the
/// test origin, and the first state it reports.
@MainActor
func bridgeState(_ body: String, url: String = "https://x.test/a") async throws -> ShellState? {
    let screen = ShellScreen(origin: URL(string: "https://x.test")!)
    var got: ShellState?
    screen.onEvent = { _, event in if case .state(let s) = event { got = s } }
    screen.webView.loadHTMLString("<!doctype html><html><head><title>Doc</title></head><body>\(body)</body></html>",
                                  baseURL: URL(string: url)!)
    for _ in 0..<200 where got == nil { try await Task.sleep(for: .milliseconds(25)) }
    return got
}

/// The header's title and its line: a value on the header wins, else the
/// element marked `data-shell-title` / `data-shell-subtitle`, else
/// GBrain's legacy `data-scope-name` / `data-scope-sub`.
@MainActor
final class HeaderTitleTests: XCTestCase {
    func testTheMarkedTitleAndSubtitleElementsAreRead() async throws {
        let s = try await bridgeState("""
        <header data-shell-chrome="header"><h1 data-shell-title> Morning
          brief </h1><p data-shell-subtitle>Ada's agent</p></header>
        """)
        XCTAssertEqual(s?.header?.title, "Morning brief")
        XCTAssertEqual(s?.header?.subtitle, "Ada's agent")
    }

    func testAValueOnTheHeaderStillWins() async throws {
        let s = try await bridgeState("""
        <header data-shell-chrome="header" data-shell-title="Said"><h1 data-shell-title>Drawn</h1></header>
        """)
        XCTAssertEqual(s?.header?.title, "Said")
    }

    func testTheLegacyScopeSelectorsAreStillRead() async throws {
        let s = try await bridgeState("""
        <header data-shell-chrome="header"><h1 data-scope-name>Harbor</h1><p data-scope-sub>Not set up</p></header>
        """)
        XCTAssertEqual(s?.header?.title, "Harbor")
        XCTAssertEqual(s?.header?.subtitle, "Not set up")
    }
}

/// The bar's title leads somewhere: a title that is a link is a button
/// that clicks it, and a `<nav data-shell-menu>` is a native menu under
/// the title, read whole into every state so it opens with no load. A
/// choice clicks the page's own link, which keeps its own `data-shell`.
@MainActor
final class TitleMenuTests: XCTestCase {
    private func load(_ body: String) async throws -> (ShellScreen, () -> [ShellScreenEvent]) {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        var events: [ShellScreenEvent] = []
        screen.onEvent = { _, e in events.append(e) }
        screen.webView.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: URL(string: "https://x.test/agents/1")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        return (screen, { events })
    }

    private func navigation(_ events: () -> [ShellScreenEvent]) async throws -> (URL?, ShellPresentation)? {
        for _ in 0..<100 {
            for e in events() { if case .navigate(let url, let present, _) = e { return (url, present) } }
            try await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    func testATitleThatIsALinkIsReportedAndClicked() async throws {
        let (screen, events) = try await load("""
        <header data-shell-chrome="header"><a href="/agents" data-shell="sheet" data-shell-title>Ada</a></header>
        """)
        XCTAssertEqual(screen.state?.header?.title, "Ada")
        XCTAssertEqual(screen.state?.header?.titleHref, "/agents")
        screen.activateTitle()
        let nav = try await navigation(events)
        XCTAssertEqual(nav?.0?.absoluteString, "https://x.test/agents")
        XCTAssertEqual(nav?.1, .sheet, "the link's own data-shell")
    }

    func testATitleThatOpensASheetOrPopoverWearsAChevronAndOneThatGoesDoesNot() async throws {
        let (popover, _) = try await load("""
        <header data-shell-chrome="header"><a href="/agents" data-shell="popover" data-shell-warm data-shell-title>Ada</a></header>
        """)
        XCTAssertEqual(popover.state?.header?.titlePresent, "popover")
        XCTAssertEqual(popover.state?.header?.titleOpens, true)
        let (push, _) = try await load(#"<header data-shell-chrome="header"><a href="/agents" data-shell-title>Ada</a></header>"#)
        XCTAssertEqual(push.state?.header?.titleOpens, false, "a title that goes somewhere is a plain button")
        XCTAssertTrue(ShellHeader(titleHref: "/new", titlePresent: "sheet").titleOpens)
        XCTAssertFalse(ShellHeader(titlePresent: "popover").titleOpens, "no link, nothing opens")
    }

    func testATitleWithNoLinkHasNoHref() async throws {
        let (screen, _) = try await load(#"<header data-shell-chrome="header"><h1 data-shell-title>Ada</h1></header>"#)
        XCTAssertNil(screen.state?.header?.titleHref)
        XCTAssertEqual(screen.state?.menu, [])
    }

    func testTheMenuIsReadInItsGroupsAndAChoiceClicksTheLink() async throws {
        let (screen, events) = try await load("""
        <nav data-shell-menu>
          <a href="/agents/new" data-shell="push" data-shell-icon="plus">New agent</a>
          <div role="group" aria-label="Agents">
            <a href="/agents/1" aria-current="page" data-shell="inline"><span data-shell-title>Ada</span>
              <span data-shell-subtitle>Working</span></a>
            <a href="/agents/2" data-shell="inline">Grace <span data-shell-subtitle>Idle</span></a>
          </div>
        </nav>
        """)
        let menu = screen.state?.menu ?? []
        XCTAssertEqual(menu.count, 2)
        XCTAssertNil(menu[0].label)
        XCTAssertEqual(menu[0].items, [ShellMenuItem(label: "New agent", icon: "plus", href: "/agents/new")])
        XCTAssertEqual(menu[1].label, "Agents")
        XCTAssertEqual(menu[1].items, [
            ShellMenuItem(label: "Ada", detail: "Working", href: "/agents/1", current: true),
            ShellMenuItem(label: "Grace", detail: "Idle", href: "/agents/2")
        ])
        screen.activate(menuItem: "/agents/new")
        let nav = try await navigation(events)
        XCTAssertEqual(nav?.0?.absoluteString, "https://x.test/agents/new")
        XCTAssertEqual(nav?.1, .push)
    }

    func testAMenuInsideTheHeaderDoesNotLendTheTitleItsWords() async throws {
        let (screen, _) = try await load("""
        <header data-shell-chrome="header"><nav data-shell-menu><a href="/agents/2"><span data-shell-title>Grace</span></a></nav>
          <h1 data-shell-title>Ada</h1></header>
        """)
        XCTAssertEqual(screen.state?.header?.title, "Ada")
        XCTAssertEqual(screen.state?.menu.first?.items.first?.label, "Grace")
    }

    func testAStateWithNoMenuKeyDecodes() throws {
        let json = #"{"url":"https://x.test/","values":{},"tabs":[],"header":{"title":"A","items":[]}}"#
        let state = try JSONDecoder().decode(ShellState.self, from: Data(json.utf8))
        XCTAssertEqual(state.menu, [])
        XCTAssertNil(state.header?.titleHref)
    }
}

/// `--shell-inset-bottom` is the reach of a bar that is drawn: 0 when no
/// bar covers the screen (a page with no tabs, a wide window, a sheet).
@MainActor
final class BottomInsetTests: XCTestCase {
    func testTheInsetIsZeroWhenNoBarCoversTheScreen() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = false
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.barMeasured(inset: 90)
        XCTAssertEqual(model.root.chromeInset, 90, "the bar is drawn: pad by its reach")

        model.present(URL(string: "https://x.test/settings")!, as: .sheet)
        XCTAssertEqual(model.sheet?.chromeInset, 0, "a sheet stands over the bar")

        model.root.receive(["kind": "state", "url": "https://x.test/hub", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertFalse(model.tabBarShown)
        XCTAssertEqual(model.root.chromeInset, 0, "a page that declares no tabs has no bar under it")

        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        XCTAssertEqual(model.root.chromeInset, 90, "the bar is back, and its last reach with it")

        model.wideLayout = true
        XCTAssertEqual(model.root.chromeInset, 0, "a wide window draws no bar")
    }
}

/// A screen's performance probe: on only while the page names a path for
/// its reports, frames measured as Apple counts hitches, and the page's own
/// script reporting the DOM's hotspots.
@MainActor
final class ProbeTests: XCTestCase {
    func testFrameStatsCountHitchesAndLateTime() throws {
        let expected = 1.0 / 60
        let stats = try XCTUnwrap(FrameStats.from(intervals: Array(repeating: expected, count: 58) + [expected * 3, expected * 2], expected: expected))
        XCTAssertEqual(stats.frames, 60)
        XCTAssertEqual(stats.hitches, 2, "a frame twice the display's or longer is a hitch")
        XCTAssertEqual(stats.maxMs, 50, accuracy: 0.01)
        // 3 frames' worth of lateness over 63 frames' worth of time.
        XCTAssertEqual(stats.hitchMsPerSecond, 3 * expected * 1000 / (63 * expected), accuracy: 0.01)
        XCTAssertNil(FrameStats.from(intervals: [], expected: expected))
    }

    func testAProMotionScreenAtRestIsJudgedByTheRateItRanAt() throws {
        // A 120 Hz screen drops to 60 Hz when nothing moves: 16.7 ms frames
        // the display promised are on time, not late.
        let still = Array(repeating: 1.0 / 60, count: 60)
        let atRest = try XCTUnwrap(FrameStats.from(intervals: still, expecteds: still))
        XCTAssertEqual(atRest.hitches, 0)
        XCTAssertEqual(atRest.hitchMsPerSecond, 0, accuracy: 0.001)
        XCTAssertEqual(atRest.expectedMs, 1000.0 / 60, accuracy: 0.01)
        // While it moves at 120 Hz, a frame of 25 ms is a hitch.
        let moving = Array(repeating: 1.0 / 120, count: 59) + [0.025]
        let stats = try XCTUnwrap(FrameStats.from(intervals: moving, expecteds: Array(repeating: 1.0 / 120, count: 60)))
        XCTAssertEqual(stats.hitches, 1)
    }

    func testAProbeRunsOnlyWhileThePageNamesAPathAndTheAppAllowsIt() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.receive(["kind": "state", "url": "https://x.test/a", "values": ["probe": "/perf"], "tabs": [], "header": NSNull()])
        XCTAssertNotNil(screen.probe)
        XCTAssertEqual(screen.state?.probe, "/perf")
        screen.receive(["kind": "state", "url": "https://x.test/b", "values": [:], "tabs": [], "header": NSNull()])
        XCTAssertNil(screen.probe, "a page that names no path runs nothing")

        let off = ShellScreen(origin: URL(string: "https://x.test")!, probes: false)
        off.receive(["kind": "state", "url": "https://x.test/a", "values": ["probe": "/perf"], "tabs": [], "header": NSNull()])
        XCTAssertNil(off.probe, "an app that turns probes off gets none")
    }

    func testAPageFindsDictationOnlyWhereTheAppCanUseTheMicrophone() async throws {
        let page = "<!doctype html><html><head></head><body><p>hi</p></body></html>"
        let off = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [])
        off.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where off.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let none = try await off.webView.evaluateJavaScript("typeof window.shellDictation") as? String
        XCTAssertEqual(none, "undefined", "a page in an app that cannot use the microphone sees nothing, as in a browser")
        XCTAssertNil(off.dictation)

        let on = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        on.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where on.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let found = try await on.webView.evaluateJavaScript(
            "[window.shellDictation.available, window.shellDictation.state, document.documentElement.classList.contains('shell-dictation')].join()"
        ) as? String
        XCTAssertEqual(found, "true,idle,true")
    }

    func testAPageListsTheMicrophonesAndPinsOneThatOutlivesBeingUnplugged() async throws {
        let page = "<!doctype html><html><head></head><body><p>hi</p></body></html>"
        let screen = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        screen.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        ShellMicrophones.pin(nil)
        let listed = try await screen.webView.callAsyncJavaScript(
            "const r = await window.shellDictation.inputs(); return [Array.isArray(r.inputs), r.selected === null, typeof r.meters].join()",
            contentWorld: .page) as? String
        XCTAssertEqual(listed, "true,true,boolean", "the system's input until the person picks one")

        // A pin to a microphone not connected is kept, named, and heard
        // around: the system's input hears until it comes back.
        screen.dictation?.receive(["op": "select", "input": "gone-mic"])
        XCTAssertEqual(ShellMicrophones.pinned, "gone-mic")
        let away = try await screen.webView.callAsyncJavaScript(
            "const r = await window.shellDictation.inputs(); return [r.selected, typeof r.missing].join()",
            contentWorld: .page) as? String
        XCTAssertEqual(away, "gone-mic,string")
        XCTAssertNotEqual(ShellMicrophones.chosen()?.id, "gone-mic")

        screen.dictation?.receive(["op": "select", "input": NSNull()])
        XCTAssertNil(ShellMicrophones.pinned, "back to the system's input")
    }

    func testDictationIsOfferedByAnAppThatExplainsTheMicrophone() {
        // The test bundle says nothing of a microphone; an app that does gets it.
        XCTAssertFalse(ShellDictation.available(in: Bundle(for: Self.self)))
        XCTAssertEqual(ShellScreen(origin: URL(string: "https://x.test")!).dictation != nil, ShellDictation.supported)
    }

    func testDictationInTheBackgroundHoldsWhatThePageMissedAndHandsItOverOnReturn() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        screen.webView.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let dictation = try XCTUnwrap(screen.dictation)
        _ = try await screen.webView.evaluateJavaScript(
            "window.seen = []; addEventListener('shell:dictation', function(e) { seen.push(e.detail.type + ':' + (e.detail.text || e.detail.state || '')) }); 1")
        dictation.awayChanged(true)
        dictation.send(["type": "level", "level": 0.5])
        dictation.send(["type": "transcript", "text": "one"])
        dictation.send(["type": "state", "state": "listening"])
        dictation.send(["type": "transcript", "text": "one two"])
        XCTAssertEqual(dictation.held?.map { $0["type"] as? String }, ["state", "transcript"],
                       "levels are dropped and only the newest transcript is kept")
        // The app going away is not the screen going: it keeps hearing.
        screen.setSuspended(true, keepsDictation: true)
        dictation.awayChanged(false)
        XCTAssertNil(dictation.held)
        for _ in 0..<40 {
            if (try await screen.webView.evaluateJavaScript("seen.length") as? Int) == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let seen = try await screen.webView.evaluateJavaScript("seen.join('|')") as? String
        XCTAssertEqual(seen, "state:listening|transcript:one two")
    }

    func testThePageHearsDictationAsWindowEventsAndItsStatusAsAnAnswer() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        screen.webView.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        // What native says arrives as `shell:dictation`, and keeps `state`.
        let heard = try await screen.webView.callAsyncJavaScript("""
            var seen = [];
            addEventListener("shell:dictation", function(e) { seen.push(e.detail.type + ":" + (e.detail.state || e.detail.text)); });
            window.__shellDictation({type: "state", state: "listening"});
            window.__shellDictation({type: "transcript", final: "Hello", volatile: " there", text: "Hello there"});
            return seen.join("|") + "|" + window.shellDictation.state;
            """, contentWorld: .page) as? String
        XCTAssertEqual(heard, "state:listening|transcript:Hello there|listening")
        // A status asked for is answered, through the bridge and back.
        let status = try await screen.webView.callAsyncJavaScript(
            "var s = await window.shellDictation.status(); return [s.type, typeof s.available, typeof s.permission].join();",
            contentWorld: .page) as? String
        XCTAssertEqual(status, "status,boolean,string")
    }

    func testDictationFollowsThePersonToTheScreenThatTakesIt() async throws {
        let page = "<!doctype html><html><body><script>window.seen = []; addEventListener('shell:dictation', function(e) { if (e.detail.type !== 'inputs') seen.push(e.detail.type + ':' + (e.detail.final || e.detail.state || '')) })</script></body></html>"
        let first = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        let second = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        first.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/a")!)
        second.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/b")!)
        for _ in 0..<200 where first.state == nil || second.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let session = try XCTUnwrap(first.dictation)
        // A session running on the first screen.
        session.state = .listening
        session.finalText = "Hello"
        ShellDictation.active = session
        defer { ShellDictation.active = nil }
        // Covering the first screen does not end it.
        first.setSuspended(true)
        XCTAssertEqual(session.state, .listening)
        // The second screen's page takes it: it hears what was heard so
        // far, and the first page hears that it was handed over.
        try await second.webView.evaluateJavaScript("window.shellDictation.claim(); 1")
        for _ in 0..<200 {
            let got = try await second.webView.evaluateJavaScript("seen.join('|')") as? String
            if got?.contains("claimed") == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let firstSeen = try await first.webView.evaluateJavaScript("seen.join('|')") as? String
        let secondSeen = try await second.webView.evaluateJavaScript("seen.join('|')") as? String
        XCTAssertEqual(secondSeen, "claimed:Hello")
        XCTAssertEqual(firstSeen, "handoff:")
        // The second page's status is the app's session, whoever started it.
        let status = try await second.webView.callAsyncJavaScript(
            "var s = await window.shellDictation.status(); return s.state;", contentWorld: .page) as? String
        XCTAssertEqual(status, "listening")
        // A screen back in view is told a session is running, so it may take it.
        first.setSuspended(false)
        for _ in 0..<200 {
            let got = try await first.webView.evaluateJavaScript("seen.join('|')") as? String
            if got?.contains("shown") == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let back = try await first.webView.evaluateJavaScript("seen.join('|')") as? String
        XCTAssertEqual(back, "handoff:|shown:listening")
        // The first screen's page, whose object holds the session that is
        // hearing into the second, takes it back for itself, by claim or by
        // a press that would start one.
        try await first.webView.evaluateJavaScript("window.shellDictation.start(); 1")
        for _ in 0..<200 {
            let got = try await first.webView.evaluateJavaScript("seen.join('|')") as? String
            if got?.contains("claimed") == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let retaken = try await first.webView.evaluateJavaScript("seen.join('|')") as? String
        XCTAssertEqual(retaken, "handoff:|shown:listening|claimed:Hello")
        let secondAfter = try await second.webView.evaluateJavaScript("seen.join('|')") as? String
        XCTAssertEqual(secondAfter, "claimed:Hello|status:listening|handoff:")
    }

    /// A page loaded ahead of being shown (a finger-down head start, a
    /// held link's preview) does not take the session from the page in
    /// front: what it says waits until its screen is shown, and then it does.
    func testAPageNotYetShownTakesDictationOnlyOnceItIs() async throws {
        let page = "<!doctype html><html><body><script>window.seen = []; addEventListener('shell:dictation', function(e) { if (e.detail.type !== 'inputs') seen.push(e.detail.type + ':' + (e.detail.final || e.detail.state || '')) })</script></body></html>"
        let front = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        let ahead = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellDictation.self])
        ahead.offstage = true
        front.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/agents/1")!)
        ahead.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/agents/2")!)
        for _ in 0..<200 where front.state == nil || ahead.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let session = try XCTUnwrap(front.dictation)
        session.state = .listening
        session.finalText = "Hello"
        ShellDictation.active = session
        defer { ShellDictation.active = nil }

        // As a page that finds a session running does: asks, and takes it.
        try await ahead.webView.evaluateJavaScript("window.shellDictation.status(); window.shellDictation.claim(); 1")
        try await Task.sleep(for: .milliseconds(400))
        let aheadBefore = try await ahead.webView.evaluateJavaScript("seen.join('|')") as? String
        let frontBefore = try await front.webView.evaluateJavaScript("seen.join('|')") as? String
        XCTAssertEqual(aheadBefore, "", "a page not shown is answered nothing and takes nothing")
        XCTAssertEqual(frontBefore, "", "the page in front keeps the session")

        // Shown: what it asked is answered, in order, and it takes it.
        ahead.offstage = false
        for _ in 0..<200 {
            let got = try await ahead.webView.evaluateJavaScript("seen.join('|')") as? String
            if got?.contains("shown") == true, got?.contains("status") == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let aheadAfter = try await ahead.webView.evaluateJavaScript("seen.join('|')") as? String
        let frontAfter = try await front.webView.evaluateJavaScript("seen.join('|')") as? String
        // The status is answered off the main thread: in any order.
        XCTAssertEqual(aheadAfter?.split(separator: "|").sorted(), ["claimed:Hello", "shown:listening", "status:listening"])
        XCTAssertEqual(frontAfter, "handoff:")
    }

    func testThePagesScriptReportsTheDOMAndItsHotspots() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        let rows = (0..<300).map { "<p>row \($0)</p>" }.joined()
        screen.webView.loadHTMLString("""
        <!doctype html><html><head><meta name="shell:probe" content="/perf"></head>
        <body><div id="list">\(rows)</div><div id="quiet"><p>one</p></div></body></html>
        """, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let json = try await screen.webView.evaluateJavaScript("JSON.stringify(window.__shellProbe.snapshot())") as? String
        let report = try XCTUnwrap(json.flatMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
        XCTAssertEqual(report["v"] as? Int, 1)
        let dom = try XCTUnwrap(report["dom"] as? [String: Any])
        XCTAssertGreaterThan(dom["nodes"] as? Int ?? 0, 300)
        let spots = try XCTUnwrap(report["hotspots"] as? [[String: Any]])
        XCTAssertEqual(spots.first?["id"] as? String, "div#list", "the heaviest part of the page leads")
    }

    #if os(macOS)
    func testTheAppHandsThePageItsNumbersWhileTheScreenIsOnShow() async throws {
        ShellProbe.interval = 0.5
        ShellProbe.onShowOverride = true
        defer { ShellProbe.interval = 10; ShellProbe.onShowOverride = nil }
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        screen.webView.frame = window.contentView!.bounds
        window.contentView!.addSubview(screen.webView)
        window.orderFront(nil)
        screen.webView.loadHTMLString("""
        <!doctype html><html><head><meta name="shell:probe" content="/perf"></head><body><p>hi</p></body></html>
        """, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.probe == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNotNil(screen.probe)
        var native: [String: Any]?
        for _ in 0..<60 where native == nil {
            try await Task.sleep(for: .milliseconds(100))
            let json = try await screen.webView.evaluateJavaScript("JSON.stringify(window.__shellProbe.snapshot().native)") as? String
            native = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        XCTAssertEqual(native?["platform"] as? String, "macos")
        XCTAssertNotNil(native?["thermal"] as? String)
        window.orderOut(nil)
    }
    #endif

    func testThePagesScriptDoesNothingWithoutTheDeclaration() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.webView.loadHTMLString("<!doctype html><html><body><p>plain</p></body></html>", baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let sent = try await screen.webView.evaluateJavaScript("window.__shellProbe.report(null) === null")
        XCTAssertEqual(sent as? Bool, true, "no path, no report")
    }
}

/// A sheet's ✕ is never beside the page's own action: alone it trails, and
/// with an action in the bar it leads.
final class SheetCloseTests: XCTestCase {
    func testCloseLeadsOnlyBesideThePagesOwnAction() {
        XCTAssertFalse(ShellHeader().closeLeads, "alone, ✕ trails")
        XCTAssertFalse(
            ShellHeader(items: [ShellHeaderItem(id: "back", label: "Back")]).closeLeads,
            "the way back is not an action beside it"
        )
        XCTAssertTrue(
            ShellHeader(items: [ShellHeaderItem(id: "action", label: "Share", icon: "square.and.arrow.up")]).closeLeads
        )
    }
}

#if os(macOS)
/// A page's file input (`<input type=file>`) opens the system's Open panel on
/// a Mac. WebKit asks the UI delegate for it and does nothing without an
/// answer, so a page's file button was dead in a Mac app.
@MainActor
final class FileInputTests: XCTestCase {
    func testAMacScreenAnswersAFileInput() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: ShellConfiguration())
        let delegate = model.root.webView.uiDelegate
        XCTAssertNotNil(delegate)
        XCTAssertTrue(
            delegate?.responds(to: #selector(WKUIDelegate.webView(_:runOpenPanelWith:initiatedByFrame:completionHandler:))) ?? false,
            "with no answer WebKit opens no panel"
        )
    }
}
#endif

/// A page's `confirm()` and `alert()` show the system's alert. WebKit asks
/// the UI delegate and answers "no" without one, so a button that asks
/// before it acts did nothing in an app.
@MainActor
final class PageAsksTests: XCTestCase {
    func testAScreenAnswersConfirmAndAlert() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: ShellConfiguration())
        let delegate = model.root.webView.uiDelegate
        XCTAssertTrue(
            delegate?.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:))) ?? false,
            "with no answer WebKit answers a confirm() with no"
        )
        XCTAssertTrue(
            delegate?.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:))) ?? false
        )
    }

    #if os(macOS)
    /// In a window: the system's alert as a sheet on it, and its first
    /// button is the page's "yes".
    func testAConfirmInAWindowIsASheetWhoseFirstButtonSaysYes() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: ShellConfiguration())
        let web = model.root.webView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        web.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(web)
        window.orderFront(nil)
        let said = Said()
        web.evaluateJavaScript("confirm('Archive it?')") { value, _ in said.value = value as? Bool }
        var sheet: NSWindow?
        for _ in 0..<100 where sheet == nil {
            try await Task.sleep(for: .milliseconds(50))
            sheet = window.attachedSheet
        }
        let shown = try XCTUnwrap(sheet, "no alert came up on the window")
        window.endSheet(shown, returnCode: .alertFirstButtonReturn)
        for _ in 0..<100 where said.value == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(said.value, true)
        web.removeFromSuperview()
        window.orderOut(nil)
    }

    @MainActor private final class Said { var value: Bool? }
    #endif

    /// A page not in a window has nowhere to ask: answered "no" at once,
    /// never left unanswered (WebKit aborts the app on a dropped handler).
    func testAConfirmWithNoWindowIsAnsweredNo() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: ShellConfiguration())
        let web = model.root.webView
        let answer: Any? = try? await web.callAsyncJavaScript("return confirm('sure?')", contentWorld: .page)
        XCTAssertEqual(answer as? Bool, false)
    }
}

/// `<nav data-shell-tabs="hidden">`: a screen that hides the bar while it is
/// on top (UIKit's hidesBottomBarWhenPushed), a chat whose composer is the
/// bottom of a phone. Its tabs still count (a wide window's sections, the
/// lanes); only the phone's bar goes, and a pop brings it back.
@MainActor
final class TabsHiddenTests: XCTestCase {
    private let origin = URL(string: "https://x.test")!

    func testAPushedScreenThatHidesTheBarHidesItUntilItIsPopped() {
        let model = ShellStackModel(origin: origin)
        model.wideLayout = false
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/chats", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.barMeasured(inset: 90)
        XCTAssertTrue(model.tabBarShown)

        model.present(URL(string: "https://x.test/users/2/chats/9")!, as: .push)
        let chat = model.visible.path.last!
        XCTAssertTrue(model.tabBarShown, "a push still loading keeps the bar beneath it")

        chat.receive(["kind": "state", "url": "https://x.test/users/2/chats/9", "values": [:], "tabs": hubTabs, "tabsHidden": true, "header": NSNull()])
        XCTAssertFalse(model.tabBarShown, "the chat hides the bar")
        XCTAssertEqual(model.sectionTabs.map(\.id), ["workspaces", "tools"], "its tabs still say the sections")
        XCTAssertEqual(chat.chromeInset, 0, "the composer sits on the safe area alone")
        XCTAssertEqual(model.lanes.count, 1)

        model.lanes[0].path.removeLast()
        model.pathDidChange(model.lanes[0].id)
        XCTAssertTrue(model.tabBarShown, "‹ back brings the bar back")
        XCTAssertEqual(model.root.chromeInset, 90, "and the list pads by it again")
    }

    func testAWideWindowKeepsItsSectionsOnAScreenThatHidesTheBar() {
        let model = ShellStackModel(origin: origin)
        model.wideLayout = true
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/chats/9", "values": [:], "tabs": hubTabs, "tabsHidden": true, "header": NSNull()])
        XCTAssertEqual(model.sectionTabs.count, 2, "the toolbar's section switch stays")
    }

    func testAStateWithoutTheKeyShowsTheBar() throws {
        let json = #"{"url":"https://x.test/","values":{},"tabs":[]}"#
        XCTAssertFalse(try JSONDecoder().decode(ShellState.self, from: Data(json.utf8)).tabsHidden)
    }

    func testTheBridgeReadsTheDeclaration() async throws {
        for (nav, hidden) in [(#"<nav data-shell-tabs="hidden">"#, true), ("<nav data-shell-tabs>", false)] {
            let screen = ShellScreen(origin: origin)
            screen.webView.loadHTMLString(
                "<!doctype html><html><body>\(nav)<a href=\"/users/2/chats\" data-shell-tab=\"workspaces\">Workspaces</a></nav></body></html>",
                baseURL: URL(string: "https://x.test/users/2/chats/9")!
            )
            for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(screen.state?.tabsHidden, hidden, nav)
            XCTAssertEqual(screen.state?.tabs.count, 1, nav)
        }
    }
}

/// A same-origin link that asks for a new window (`target="_blank"`) is
/// pushed as a new screen; another origin still goes outside.
@MainActor
final class NewWindowLinkTests: XCTestCase {
    func testASameOriginBlankTargetIsPushedAndAnotherOriginGoesOutside() {
        var opened: [URL] = []
        var configuration = ShellConfiguration()
        configuration.externalLinks = .systemBrowser
        configuration.openExternally = { opened.append($0) }
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: configuration)
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])

        model.root.windowRequested(URL(string: "https://x.test/docs/7")!)
        XCTAssertEqual(model.visible.path.count, 1, "pushed, not loaded over the screen")
        XCTAssertEqual(model.visible.path.last?.requestedURL?.path, "/docs/7")
        XCTAssertNil(model.root.requestedURL.flatMap { $0.path == "/docs/7" ? $0 : nil }, "the screen beneath keeps its page")

        model.root.windowRequested(URL(string: "https://elsewhere.test/")!)
        XCTAssertEqual(opened.map(\.host), ["elsewhere.test"])
        XCTAssertEqual(model.visible.path.count, 1)
    }

    func testTheBridgeLeavesATargetedLinkToWebKit() {
        // `deeper()` never claims a link that names a window, so WebKit
        // asks the UI delegate, which is where the push is made.
        XCTAssertTrue(ShellBridge.source(queries: [:]).contains(#"a.hasAttribute("target")"#))
    }
}

/// GBrain's special names, each also said generically: the tab that is
/// you (`data-shell-account`, legacy id `account`) and whose pages these
/// are (`<meta name="shell:account">`, legacy `/users/:id`).
@MainActor
final class GenericDeclarationTests: XCTestCase {
    func testATabDeclaredAsTheAccountStandsApartWhateverItsId() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        let tabs: [[String: Any]] = [
            ["id": "agents", "label": "Agents", "href": "https://x.test/agents", "active": true],
            ["id": "files", "label": "Files", "href": "https://x.test/files", "active": false],
            ["id": "me", "label": "Me", "href": "https://x.test/me", "detail": "ada@x.test", "account": true, "active": false]
        ]
        model.root.receive(["kind": "state", "url": "https://x.test/agents", "values": [:], "tabs": tabs, "header": NSNull()])
        XCTAssertEqual(model.sectionTabs.map(\.id), ["agents", "files"])
        XCTAssertEqual(model.accountTab?.id, "me")
        XCTAssertEqual(model.accountDetail, "ada@x.test")
        model.activateTab("me", page: true)
        XCTAssertNil(model.activeSection, "no section is lit on you")
    }

    func testTheLegacyAccountIdStillCountsAndFalseOptsOut() {
        XCTAssertTrue(ShellTab(id: "account", label: "A", active: false).isAccount)
        var tab = ShellTab(id: "account", label: "A", active: false)
        tab.account = false
        XCTAssertFalse(tab.isAccount)
    }

    func testThePagesOwnAccountWinsOverTheUsersPath() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let said = ShellState(url: "https://x.test/users/1/agents", values: ["account": "team-7"], tabs: [])
        XCTAssertEqual(model.account(of: said), "team-7")
        let legacy = ShellState(url: "https://x.test/users/1/agents", tabs: [])
        XCTAssertEqual(model.account(of: legacy), "1")
        XCTAssertNil(model.account(of: ShellState(url: "https://x.test/agents", tabs: [])))
    }

    func testTheBridgeReadsBothDeclarations() async throws {
        let s = try await bridgeState("""
        <meta name="shell:account" content="team-7">
        <nav data-shell-tabs><a href="/agents" data-shell-tab="agents">Agents</a>
          <a href="/me" data-shell-tab="me" data-shell-account>Me</a></nav>
        """)
        XCTAssertEqual(s?.values["account"] ?? nil, "team-7")
        XCTAssertEqual(s?.tabs.map(\.isAccount), [false, true])
    }
}

/// `stop()` is the mirror of `start()`: an app that changes origin stops
/// the old model and makes a new one.
@MainActor
final class StopTests: XCTestCase {
    func testStopEndsTheMonitorClosesPresentationsAndSilencesEveryScreen() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/users/2/workspaces", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.present(URL(string: "https://x.test/settings")!, as: .sheet)
        let sheet = model.sheet!
        XCTAssertNotNil(model.pathMonitor)

        model.stop()
        XCTAssertTrue(model.stopped)
        XCTAssertNil(model.pathMonitor, "no monitor left running")
        XCTAssertNil(model.sheet)
        XCTAssertNil(model.root.onEvent, "a stopped screen reports to no one")
        XCTAssertNil(sheet.onEvent)
        XCTAssertEqual(model.root.navigationPolicy?(URL(string: "https://x.test/")!), false, "nothing more loads")

        model.start()
        XCTAssertEqual(model.root.requestedURL?.path, nil, "a stopped model does not start again")
    }
}

/// An HTTP authentication challenge from the origin goes to the app's
/// hook when it sets one; with none, and for any other host or method,
/// WebKit's default handling stands, as before.
@MainActor
final class AuthenticationChallengeTests: XCTestCase {
    final class Sender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    private func challenge(host: String = "x.test", port: Int = 443, method: String = NSURLAuthenticationMethodHTTPBasic) -> URLAuthenticationChallenge {
        let space = URLProtectionSpace(host: host, port: port, protocol: "https", realm: "staging", authenticationMethod: method)
        return URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                                          failureResponse: nil, error: nil, sender: Sender())
    }

    func testWithNoHookTheDefaultHandlingStands() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        let (disposition, credential) = await model.root.answer(challenge())
        XCTAssertEqual(disposition, .performDefaultHandling)
        XCTAssertNil(credential)
    }

    func testTheHookAnswersTheOriginsBasicChallengeOnly() async {
        var configuration = ShellConfiguration()
        configuration.authenticate = { _ in (.useCredential, URLCredential(user: "a", password: "b", persistence: .forSession)) }
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: configuration)
        let ours = await model.root.answer(challenge())
        XCTAssertEqual(ours.0, .useCredential)
        XCTAssertEqual(ours.1?.user, "a")
        let elsewhere = await model.root.answer(challenge(host: "evil.test"))
        XCTAssertEqual(elsewhere.0, .performDefaultHandling, "another host never sees the app's credential")
        let otherPort = await model.root.answer(challenge(port: 8443))
        XCTAssertEqual(otherPort.0, .performDefaultHandling)
        let trust = await model.root.answer(challenge(method: NSURLAuthenticationMethodServerTrust))
        XCTAssertEqual(trust.0, .performDefaultHandling, "server trust is WebKit's")
        model.present(URL(string: "https://x.test/settings")!, as: .sheet)
        let sheet = await model.sheet!.answer(challenge())
        XCTAssertEqual(sheet.0, .useCredential, "every screen the stack makes carries the hook")
    }
}

/// The certificate the app's own origin presents over https is the app's
/// to judge when it sets `trustServer` (a self-hosted server known by its
/// key): trusted, refused, or left to the system. Any other host, port or
/// scheme, and every origin with no hook, is the system's, as before.
@MainActor
final class ServerTrustTests: XCTestCase {
    /// A protection space as a TLS connection makes one: it carries the
    /// server's trust, which only a real connection can set.
    final class TrustSpace: URLProtectionSpace, @unchecked Sendable {
        let trust: SecTrust
        init(host: String, port: Int, trust: SecTrust) {
            self.trust = trust
            super.init(host: host, port: port, protocol: "https", realm: nil,
                       authenticationMethod: NSURLAuthenticationMethodServerTrust)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var serverTrust: SecTrust? { trust }
    }

    // A self-signed P-256 certificate for x.test, made for this test.
    private static let certificate = "MIIBdjCCAR2gAwIBAgIULP6+rS5NJHO163CUczeZCbWk2qowCgYIKoZIzj0EAwIwETEPMA0GA1UEAwwGeC50ZXN0MB4XDTI2MTIwODIxMzQxMVoXDTM2MTIwNTIxMzQxMVowETEPMA0GA1UEAwwGeC50ZXN0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEdroym6e1nT3Ccw5I7EwXYR637RwilNrZw6OIeBnoL5MaK3naPjcyGl92t2SpI66Lc29dqX9nuMdIh/CclJ9ysKNTMFEwHQYDVR0OBBYEFDYQF3HUDWF7bWmUknEWzChNRjuuMB8GA1UdIwQYMBaAFDYQF3HUDWF7bWmUknEWzChNRjuuMA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDRwAwRAIgTMLWNc3KVUv5aBGeVvYyZl6Rm+k0u1VM6TGUzKKayCQCIAhBw3+mPyVrGfeVLAyfAIx2ZSq8Mxvi5EhcCg9f33hX"

    private func challenge(host: String = "x.test", port: Int = 8443) -> URLAuthenticationChallenge {
        let certificate = SecCertificateCreateWithData(nil, Data(base64Encoded: Self.certificate)! as CFData)!
        var trust: SecTrust?
        SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, host as CFString), &trust)
        return URLAuthenticationChallenge(protectionSpace: TrustSpace(host: host, port: port, trust: trust!),
                                          proposedCredential: nil, previousFailureCount: 0,
                                          failureResponse: nil, error: nil,
                                          sender: AuthenticationChallengeTests.Sender())
    }

    private func model(_ origin: String, _ answer: Bool?, asked: @escaping (URL) -> Void = { _ in }) -> ShellStackModel {
        var configuration = ShellConfiguration()
        configuration.trustServer = { _, origin in asked(origin); return answer }
        return ShellStackModel(origin: URL(string: origin)!, configuration: configuration)
    }

    func testWithNoHookTheSystemJudges() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test:8443")!)
        let (disposition, _) = await model.root.answer(challenge())
        XCTAssertEqual(disposition, .performDefaultHandling)
    }

    func testTheHookTrustsRefusesOrDefersForTheOriginOnly() async {
        var asked: [URL] = []
        let trusting = model("https://x.test:8443", true) { asked.append($0) }
        let ours = await trusting.root.answer(challenge())
        XCTAssertEqual(ours.0, .useCredential)
        XCTAssertNotNil(ours.1, "the answer carries the server's own trust")
        XCTAssertEqual(asked, [URL(string: "https://x.test:8443")!])

        let elsewhere = await trusting.root.answer(challenge(host: "evil.test"))
        XCTAssertEqual(elsewhere.0, .performDefaultHandling, "another host's certificate is the system's")
        let otherPort = await trusting.root.answer(challenge(port: 443))
        XCTAssertEqual(otherPort.0, .performDefaultHandling)
        XCTAssertEqual(asked.count, 1, "the hook is never asked about another origin")

        let plain = model("http://x.test:8443", true)
        let notTLS = await plain.root.answer(challenge())
        XCTAssertEqual(notTLS.0, .performDefaultHandling, "an http origin trusts no certificate")

        let refused = await model("https://x.test:8443", false).root.answer(challenge())
        XCTAssertEqual(refused.0, .cancelAuthenticationChallenge)
        XCTAssertNil(refused.1)

        let deferred = await model("https://x.test:8443", nil).root.answer(challenge())
        XCTAssertEqual(deferred.0, .performDefaultHandling)

        trusting.present(URL(string: "https://x.test:8443/settings")!, as: .sheet)
        let sheet = await trusting.sheet!.answer(challenge())
        XCTAssertEqual(sheet.0, .useCredential, "every screen the stack makes carries the hook")
    }

    func testTheDefaultPortIsTheOrigins() async {
        let model = model("https://x.test", true)
        let ours = await model.root.answer(challenge(port: 443))
        XCTAssertEqual(ours.0, .useCredential)
    }

    func testABasicHookDoesNotJudgeCertificates() async {
        var configuration = ShellConfiguration()
        configuration.authenticate = { _ in (.useCredential, nil) }
        let model = ShellStackModel(origin: URL(string: "https://x.test:8443")!, configuration: configuration)
        let (disposition, _) = await model.root.answer(challenge())
        XCTAssertEqual(disposition, .performDefaultHandling)
    }
}

/// The chrome's tint is the page's CSS `accent-color`, read off the root
/// element as computed (so it follows the page's own media queries); a
/// page that sets none, or says `auto`, leaves the app's accent.
@MainActor
final class AccentColorTests: XCTestCase {
    func testTheRootsAccentColorIsReportedAsAColour() async throws {
        let s = try await bridgeState("<style>:root { accent-color: #0a7d55 }</style><p>x</p>")
        XCTAssertEqual(s?.accentColor, "rgb(10, 125, 85)")
    }

    func testAutoOrNothingIsNoColour() async throws {
        let none = try await bridgeState("<p>x</p>")
        XCTAssertNil(none?.accentColor)
        let auto = try await bridgeState("<style>:root { accent-color: auto }</style><p>x</p>")
        XCTAssertNil(auto?.accentColor)
    }

    func testTheModelTintsFromTheTopScreen() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        XCTAssertNil(model.accentColor, "no page accent: the app's own")
        model.root.receive(["kind": "state", "url": "https://x.test/", "values": ["accentColor": "rgb(10, 125, 85)"], "tabs": [], "header": NSNull()])
        XCTAssertEqual(model.accentColor, Color.cssHex("rgb(10, 125, 85)"))
    }
}

/// Several windows: a same-origin link asked for in a new window
/// (Command-click) goes to the app's `openWindow`, which makes a window
/// with its own model. With no hook, nothing opens a window.
@MainActor
final class OpenWindowTests: XCTestCase {
    private func state(_ url: String, present: String? = nil, sidebar: String? = nil, tabs: [[String: Any]] = []) -> [String: Any] {
        var body: [String: Any] = ["kind": "state", "url": url, "values": present.map { ["present": $0] } ?? [:], "tabs": tabs, "header": NSNull()]
        if let sidebar { body["panes"] = ["sidebar": sidebar] }
        return body
    }

    func testANewWindowRequestGoesToTheAppsHookAndOnlyForThisOrigin() {
        var windows: [ShellWindowRequest] = []
        var outside: [URL] = []
        var configuration = ShellConfiguration()
        configuration.externalLinks = .systemBrowser
        configuration.openExternally = { outside.append($0) }
        configuration.openWindow = { windows.append($0) }
        let model = ShellStackModel(origin: URL(string: "https://x.test")!, configuration: configuration)
        model.root.receive(["kind": "state", "url": "https://x.test/agents", "values": [:], "tabs": hubTabs, "header": NSNull()])

        model.root.windowRequested(URL(string: "https://x.test/agents/2")!, newWindow: true)
        XCTAssertEqual(windows.map(\.url.path), ["/agents/2"])
        XCTAssertEqual(windows.first?.kind, .main, "a window the person asked for is the app again, there")
        XCTAssertEqual(windows.first?.opener, model.id)
        XCTAssertTrue(model.visible.path.isEmpty, "a new window, not a push")

        model.root.windowRequested(URL(string: "https://elsewhere.test/")!, newWindow: true)
        XCTAssertEqual(windows.count, 1, "another origin never opens an app window")
        XCTAssertEqual(outside.map(\.host), ["elsewhere.test"])

        model.root.windowRequested(URL(string: "https://x.test/agents/3")!)
        XCTAssertEqual(windows.count, 1, "target=_blank with no modifier still pushes")
        XCTAssertEqual(model.visible.path.count, 1)
    }

    func testANewWindowsModelStartsAtTheURLItWasHanded() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.start(at: URL(string: "https://x.test/agents/2")!)
        XCTAssertEqual(model.root.requestedURL?.path, "/agents/2")
        XCTAssertEqual(model.kind, .main)
        let other = ShellStackModel(origin: URL(string: "https://x.test")!)
        other.start(at: URL(string: "https://elsewhere.test/agents/2")!)
        XCTAssertEqual(other.root.requestedURL?.absoluteString, "https://x.test")
    }

    /// What crosses to the app is the whole of what the window is: the
    /// system can keep it, so a window restored at launch is the kind it was.
    func testARequestIsAValueTheSystemCanKeepAndOnePageIsOneWindow() throws {
        let asked = ShellWindowRequest(url: URL(string: "https://x.test/agents/1/settings")!, kind: .page, opener: UUID())
        let kept = try JSONDecoder().decode(ShellWindowRequest.self, from: JSONEncoder().encode(asked))
        XCTAssertEqual(kept.kind, .page)
        XCTAssertEqual(kept.opener, asked.opener)
        XCTAssertEqual(asked, ShellWindowRequest(url: asked.url, kind: .page), "the same page asked for again is the window already open")
        XCTAssertNotEqual(asked, ShellWindowRequest(url: asked.url, kind: .main))
    }

    /// A link that says `data-shell="window"` opens a page window: a sheet
    /// that is a window. Its kind is handed over, not worked out, and it
    /// has no sidebar, no tabs and no memory whatever a page in it says.
    func testAPageWindowIsItsPageWhateverThePageSays() {
        let origin = URL(string: "https://windows.test")!
        let key = "hyperkit.v2.sidebarPane." + origin.absoluteString
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let suite = "hyperkit.tests.windows.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var windows: [ShellWindowRequest] = []
        var configuration = ShellConfiguration()
        configuration.openWindow = { windows.append($0) }

        let main = ShellStackModel(origin: origin, configuration: configuration)
        main.defaults = defaults
        main.wideLayout = true
        main.root.receive(state("https://windows.test/agents/1", sidebar: "https://windows.test/agents", tabs: hubTabs))
        XCTAssertTrue(main.splits(main.lanes[0]))
        let place = main.launchURL

        let settings = URL(string: "https://windows.test/agents/1/settings")!
        main.present(settings, as: .window)
        #if os(macOS)
        XCTAssertEqual(windows, [ShellWindowRequest(url: settings, kind: .page)])
        XCTAssertEqual(windows.first?.opener, main.id)
        XCTAssertNil(main.sheet, "the app's window, not a sheet")
        #else
        XCTAssertTrue(windows.isEmpty)
        XCTAssertNotNil(main.sheet, "a sheet where the app opens no windows")
        #endif

        let page = ShellStackModel(origin: origin, configuration: configuration)
        page.defaults = defaults
        page.wideLayout = true
        page.open(ShellWindowRequest(url: settings, kind: .page, opener: main.id))
        XCTAssertEqual(page.kind, .page)
        XCTAssertEqual(page.root.requestedURL, settings)
        XCTAssertFalse(page.splits(page.lanes[0]), "no sidebar from memory before the page says")

        // A page that declares everything a main window draws changes nothing.
        page.root.receive(state(settings.absoluteString, sidebar: "https://windows.test/agents", tabs: hubTabs))
        XCTAssertNil(page.drawerURL(for: page.lanes[0]))
        XCTAssertFalse(page.splits(page.lanes[0]))
        XCTAssertTrue(page.lineageTabs.isEmpty)
        XCTAssertEqual(main.launchURL, place, "a page window is not where a launch looks")
        XCTAssertEqual(main.lastSidebarPane, "https://windows.test/agents")

        // A window asked for from a page window is the main window's.
        page.present(URL(string: "https://windows.test/agents/1/turns/7")!, as: .window)
        #if os(macOS)
        XCTAssertEqual(windows.last?.opener, main.id)
        #endif
    }

    /// `dismiss` closes whatever is on top, and in a page window with
    /// nothing over its page that is the window. In a main window it has
    /// nothing to close and the link loads.
    func testDoneClosesAPageWindow() {
        let origin = URL(string: "https://x.test")!
        let page = ShellStackModel(origin: origin)
        page.open(ShellWindowRequest(url: URL(string: "https://x.test/agents/1/settings")!, kind: .page))
        var closed = 0
        page.closeWindow = { _ in closed += 1 }
        XCTAssertTrue(page.dismissTop())
        XCTAssertEqual(closed, 1)

        let main = ShellStackModel(origin: origin)
        main.closeWindow = { _ in closed += 1 }
        XCTAssertFalse(main.dismissTop(), "the person's window is theirs to close")
        XCTAssertEqual(closed, 1)
    }

    /// A page window's flow lands as a sheet's does: once a page of it has
    /// declared the flow, a page that does not closes the window and the
    /// window that opened it shows the landing. A push inside is the
    /// flow's next page, in place.
    func testAPageWindowsFlowLandsInTheWindowThatOpenedIt() async throws {
        let origin = URL(string: "https://x.test")!
        var configuration = ShellConfiguration()
        configuration.settleCookies = {}
        let main = ShellStackModel(origin: origin, configuration: configuration)
        main.root.receive(state("https://x.test/agents/1", tabs: hubTabs))

        let page = ShellStackModel(origin: origin, configuration: configuration)
        var closed = 0
        page.closeWindow = { _ in closed += 1 }
        page.open(ShellWindowRequest(url: URL(string: "https://x.test/agents/1/settings")!, kind: .page, opener: main.id))
        page.root.receive(state("https://x.test/agents/1/settings", present: "sheet"))

        page.present(URL(string: "https://x.test/agents/1/settings/model")!, as: .push)
        XCTAssertTrue(page.visible.path.isEmpty, "the flow's next page loads in place")
        XCTAssertEqual(page.root.requestedURL?.path, "/agents/1/settings/model")
        page.root.receive(state("https://x.test/agents/1/settings/model", present: "sheet"))
        XCTAssertEqual(closed, 0)

        // Archived: the page goes home. Home is not the window's to show.
        page.root.receive(state("https://x.test/"))
        XCTAssertEqual(closed, 1)
        for _ in 0..<50 where main.root.requestedURL?.path != "/" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(main.root.requestedURL?.path, "/", "the window that opened it shows the landing")
    }

    /// A page window whose pages never declare a flow (a conversation in a
    /// window of its own) keeps its links: a push pushes, nothing lands.
    func testAPageWindowWithNoFlowKeepsItsLinks() {
        let origin = URL(string: "https://x.test")!
        let page = ShellStackModel(origin: origin)
        var closed = 0
        page.closeWindow = { _ in closed += 1 }
        page.open(ShellWindowRequest(url: URL(string: "https://x.test/agents/1/chat")!, kind: .page))
        page.root.receive(state("https://x.test/agents/1/chat"))
        page.present(URL(string: "https://x.test/agents/1/chat/turns/7")!, as: .push)
        XCTAssertEqual(page.visible.path.count, 1)
        page.root.receive(state("https://x.test/agents/2/chat"))
        XCTAssertEqual(closed, 0)
    }

    #if os(macOS)
    /// What is drawn, not what a flag says: a main window whose page
    /// declares a sidebar is a split, and a page window showing the very
    /// same page has no split in it at any moment.
    func testAPageWindowNeverDrawsASplit() async throws {
        let origin = URL(string: "https://drawn.test")!
        let key = "hyperkit.v2.sidebarPane." + origin.absoluteString
        UserDefaults.standard.set("https://drawn.test/agents", forKey: key) // the last launch was split
        defer { UserDefaults.standard.removeObject(forKey: key) }

        func window(_ model: ShellStackModel) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ShellStack(model: model))
            window.orderFront(nil)
            return window
        }
        func splits(in view: NSView?) -> Int {
            guard let view else { return 0 }
            return (view is NSSplitView ? 1 : 0) + view.subviews.reduce(0) { $0 + splits(in: $1) }
        }

        let page = ShellStackModel(origin: origin)
        page.open(ShellWindowRequest(url: URL(string: "https://drawn.test/agents/1/settings")!, kind: .page))
        let pageWindow = window(page)
        var seen = 0
        for step in 0..<12 {
            if step == 4 { page.root.receive(state("https://drawn.test/", sidebar: "https://drawn.test/agents", tabs: hubTabs)) }
            try await Task.sleep(for: .milliseconds(50))
            seen = max(seen, splits(in: pageWindow.contentView))
        }
        XCTAssertEqual(seen, 0, "a page window drew a split")
        pageWindow.orderOut(nil)

        let main = ShellStackModel(origin: origin)
        main.root.receive(state("https://drawn.test/", sidebar: "https://drawn.test/agents", tabs: hubTabs))
        let mainWindow = window(main)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(splits(in: mainWindow.contentView), 0, "the same server's main window is split from the start")
        mainWindow.orderOut(nil)
        page.stop(); main.stop()
    }
    #endif

    func testWithNoHookACommandClickOpensAsAPlainOne() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/agents", "values": [:], "tabs": hubTabs, "header": NSNull()])
        XCTAssertEqual(model.root.openWindow?(URL(string: "https://x.test/agents/2")!), false, "nothing opens a window until the app sets one")
        model.root.windowRequested(URL(string: "https://x.test/agents/2")!, newWindow: true)
        XCTAssertEqual(model.visible.path.count, 1)
    }
}

/// Warm presentations: a link that says `data-shell-warm` on a popover or
/// sheet has its destination made ahead of time, loaded and connected, and
/// presenting it takes that screen. One per URL, at most two, dropped when
/// no page on the stack asks, kept for next time after it closes.
@MainActor
final class WarmPresentationTests: XCTestCase {
    private func state(_ url: String, warm: [(String, String)]) -> [String: Any] {
        ["kind": "state", "url": url, "values": [:], "tabs": hubTabs, "header": NSNull(),
         "warm": warm.map { ["href": $0.0, "present": $0.1] }]
    }

    func testTheBridgeReportsWarmPopoverAndSheetLinksOnly() async throws {
        let s = try await bridgeState("""
        <a href="/agents" data-shell="popover" data-shell-warm>Agents</a>
        <a href="/new" data-shell="sheet" data-shell-warm>New</a>
        <a href="/x" data-shell="push" data-shell-warm>Pushed</a>
        <a href="/y" data-shell="popover">Cold</a>
        """)
        XCTAssertEqual(s?.warm, [ShellWarmLink(href: "https://x.test/agents", present: "popover"),
                                 ShellWarmLink(href: "https://x.test/new", present: "sheet")])
    }

    func testAWarmScreenIsMadeAheadSharedAndTakenWhenPresented() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(state("https://x.test/agents/1", warm: [("https://x.test/agents", "popover")]))
        XCTAssertEqual(model.warm.count, 1)
        let ready = model.warm[0].screen
        XCTAssertEqual(ready.requestedURL?.path, "/agents", "loading now, before any tap")
        XCTAssertFalse(model.allScreens.contains(where: { $0 === ready }), "not a screen of the stack until shown")
        XCTAssertTrue(model.top === model.root, "never the top screen")

        // A pushed page asking for the same URL shares it.
        model.present(URL(string: "https://x.test/agents/1/files")!, as: .push)
        model.visible.path[0].receive(state("https://x.test/agents/1/files", warm: [("https://x.test/agents", "popover")]))
        XCTAssertEqual(model.warm.count, 1)
        XCTAssertTrue(model.warm[0].screen === ready)

        model.present(URL(string: "https://x.test/agents")!, as: .popover)
        XCTAssertTrue(model.popover === ready, "presenting takes the ready screen")

        // While idle it says nothing to the stack: a state from it changes no lane.
        model.popover = nil
        XCTAssertTrue(model.isIdleWarm(ready), "kept for next time")
        ready.receive(state("https://x.test/agents", warm: []))
        XCTAssertEqual(model.visible.path.count, 1)
    }

    func testAWarmScreenThatWentElsewhereIsBroughtBackWhenItCloses() async {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(state("https://x.test/agents/1", warm: [("https://x.test/agents", "popover")]))
        let ready = model.warm[0].screen
        model.present(URL(string: "https://x.test/agents")!, as: .popover)
        ready.receive(["kind": "state", "url": "https://x.test/agents/archive", "values": ["present": "popover"], "tabs": [], "header": NSNull()])
        ready.load(URL(string: "https://x.test/agents/archive")!)
        model.popover = nil
        XCTAssertEqual(ready.requestedURL?.path, "/agents/archive", "untouched while it closes: it would redraw as it shrank")
        let restored = await eventually { ready.requestedURL?.path == "/agents" }
        XCTAssertTrue(restored, "loaded back at its own URL once it has gone, ready again")
    }

    func testAWarmScreenOpenedAgainBeforeItsRestoreIsRestoredThen() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(state("https://x.test/agents/1", warm: [("https://x.test/agents", "popover")]))
        let ready = model.warm[0].screen
        model.present(URL(string: "https://x.test/agents")!, as: .popover)
        ready.load(URL(string: "https://x.test/agents/archive")!)
        model.popover = nil
        model.present(URL(string: "https://x.test/agents")!, as: .popover)
        XCTAssertTrue(model.popover === ready)
        XCTAssertEqual(ready.requestedURL?.path, "/agents")
    }

    func testWarmScreensAreCappedAndDroppedWhenNoPageAsks() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(state("https://x.test/a", warm: [
            ("https://x.test/one", "popover"), ("https://x.test/two", "sheet"), ("https://x.test/three", "sheet"),
            ("https://elsewhere.test/four", "popover")]))
        XCTAssertEqual(model.warm.map(\.url.path), ["/one", "/two"], "at most two, and only this origin")
        let dropped = model.warm[0].screen
        model.root.receive(state("https://x.test/b", warm: []))
        XCTAssertTrue(model.warm.isEmpty)
        XCTAssertNil(dropped.onEvent, "stopped when no page asks")
    }

    func testAnOldStateWithNoWarmKeyDecodes() throws {
        let json = #"{"url":"https://x.test/","warm":[{"href":"https://x.test/a","present":"drawer"}]}"#
        XCTAssertEqual(try JSONDecoder().decode(ShellState.self, from: Data(json.utf8)).warm, [], "an unknown presentation is dropped")
    }
}

/// A popover the bar's title opened stands under the title, a popover on
/// a phone too, sized to its page; every other popover keeps today's form.
@MainActor
final class TitlePopoverTests: XCTestCase {
    func testAPopoverFromTheTitleIsAnchoredToItAndOthersAreNot() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/agents/1", "values": [:], "tabs": hubTabs, "header": NSNull()])
        model.root.receive(["kind": "navigate", "href": "https://x.test/agents", "present": "popover", "anchor": "title"])
        XCTAssertNotNil(model.popover)
        XCTAssertTrue(model.popoverTitle === model.root)
        XCTAssertTrue(model.root.titlePopover === model.popover, "the title draws it")
        model.popover = nil
        XCTAssertNil(model.root.titlePopover)
        XCTAssertNil(model.popoverTitle)

        model.root.receive(["kind": "navigate", "href": "https://x.test/help", "present": "popover"])
        XCTAssertNotNil(model.popover)
        XCTAssertNil(model.popoverTitle, "any other popover keeps today's form")
    }

    func testTheBridgeMarksTheTitlesOwnClickAndReportsTheHeight() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        var anchors: [Bool] = []
        screen.onEvent = { s, e in if case .navigate = e { anchors.append(s.navigatedFromTitle) } }
        screen.webView.loadHTMLString("""
        <!doctype html><html><body style="margin:0"><header data-shell-chrome="header">
        <a id="t" href="/agents" data-shell="popover" data-shell-title>Ada</a></header>
        <div style="height:300px"></div></body></html>
        """, baseURL: URL(string: "https://x.test/agents/1")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertGreaterThanOrEqual(screen.state?.height ?? 0, 300)
        screen.activateTitle()
        for _ in 0..<100 where anchors.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await screen.webView.evaluateJavaScript("document.getElementById('t').click(); 1")
        for _ in 0..<100 where anchors.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(anchors, [true, false], "the title's tap is marked; the same link clicked in the page is not")
    }

    func testThePopoverIsItsPagesHeightUpToMostOfTheWindow() {
        let window = CGSize(width: 402, height: 874)
        XCTAssertEqual(TitlePopover.size(content: 300, container: window), CGSize(width: 360, height: 300))
        XCTAssertEqual(TitlePopover.size(content: 4000, container: window).height, 874 * 0.6, accuracy: 0.5)
        XCTAssertEqual(TitlePopover.size(content: 20, container: window).height, 120)
    }
}

/// Leaving a popover or sheet: a page that does not declare the
/// presentation is the landing, shown by the screen beneath in place; a
/// `push` landing is pushed only when it is beneath that screen's page, so
/// choosing another item never grows the stack.
@MainActor
final class LandingTests: XCTestCase {
    private func st(_ url: String, _ present: String? = nil) -> [String: Any] {
        ["kind": "state", "url": url, "values": present.map { ["present": $0] } ?? [:], "tabs": hubTabs, "header": NSNull()]
    }

    func testChoosingAnotherAgentFromTheSwitcherLoadsInPlaceAndClosesIt() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/agents"))
        model.present(URL(string: "https://x.test/agents/1")!, as: .push)
        let agent = model.visible.path[0]
        agent.receive(st("https://x.test/agents/1", "push"))
        model.present(URL(string: "https://x.test/switch")!, as: .popover)
        let popover = model.popover!
        popover.receive(st("https://x.test/switch", "popover"))
        popover.receive(st("https://x.test/agents/2", "push"))
        XCTAssertNil(model.popover, "the popover closes at once")
        let landed = await eventually { agent.requestedURL?.path == "/agents/2" }
        XCTAssertTrue(landed, "the screen beneath shows it in place")
        XCTAssertEqual(model.visible.path.count, 1, "a push landing beside the page does not grow the stack")
    }

    func testAPopoverWhosePagesNeverDeclaredItKeepsItsLinksInside() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/agents"))
        model.present(URL(string: "https://x.test/help")!, as: .popover)
        model.popover!.receive(st("https://x.test/help"))
        model.popover!.receive(st("https://x.test/help/2"))
        XCTAssertNotNil(model.popover, "today's behaviour for a popover that never opted in")
    }

    func testAPushLandingFromAStepPageOfASheetDoesNotPushBesideTheScreenBeneath() async throws {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/agents"))
        model.present(URL(string: "https://x.test/agents/9")!, as: .push)
        let agent = model.visible.path[0]
        agent.receive(st("https://x.test/agents/9", "push"))
        model.present(URL(string: "https://x.test/agents/9/move")!, as: .sheet)
        model.sheet!.receive(st("https://x.test/agents/9/move", "sheet"))
        model.sheet!.receive(st("https://x.test/agents/9/move/step-2", "sheet"))
        model.sheet!.receive(st("https://x.test/agents/2", "push"))
        let landed = await eventually { agent.requestedURL?.path == "/agents/2" }
        XCTAssertTrue(landed)
        XCTAssertEqual(model.visible.path.count, 1, "the stack keeps its depth")
    }

    func testAPopoversPageIsHiddenFromTheMomentItNavigatesUntilItStaysOrLands() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/agents/1"))
        model.present(URL(string: "https://x.test/switch")!, as: .popover)
        let popover = model.popover!
        popover.receive(st("https://x.test/switch", "popover"))
        XCTAssertFalse(model.popoverConcealed)
        popover.receive(["kind": "loading", "on": true, "reason": "patch"])
        XCTAssertFalse(model.popoverConcealed, "a patch stays on the page")
        popover.receive(["kind": "loading", "on": true, "reason": "redirect"])
        XCTAssertTrue(model.popoverConcealed, "a LiveView navigation draws its page before it reports")
        popover.receive(st("https://x.test/switch/archived", "popover"))
        XCTAssertFalse(model.popoverConcealed, "a page that stays shows")
        popover.webView(popover.webView, didStartProvisionalNavigation: nil)
        XCTAssertTrue(model.popoverConcealed, "a new document too")
        popover.receive(st("https://x.test/agents/2"))
        XCTAssertNil(model.popover, "the landing closes it")
        XCTAssertTrue(model.conceals(popover), "and it stays hidden while it goes away: it shows the landing")
    }

    func testAWarmPopoverThatLandedIsShownAgainOnceRestoredOrReopened() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(["kind": "state", "url": "https://x.test/agents/1", "values": [:], "tabs": hubTabs, "header": NSNull(),
                            "warm": [["href": "https://x.test/switch", "present": "popover"]]])
        model.present(URL(string: "https://x.test/switch")!, as: .popover)
        let popover = model.popover!
        popover.receive(st("https://x.test/switch", "popover"))
        popover.receive(st("https://x.test/agents/2"))
        XCTAssertTrue(model.conceals(popover))
        model.present(URL(string: "https://x.test/switch")!, as: .popover)
        XCTAssertTrue(model.popover === popover)
        XCTAssertFalse(model.conceals(popover), "opened again, back at its own page")
    }

    func testAPopoverWhoseFlowDoesNotLandIsNeverHidden() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/agents/1"))
        model.present(URL(string: "https://x.test/help")!, as: .popover)
        model.popover!.receive(st("https://x.test/help"))
        model.popover!.receive(["kind": "loading", "on": true, "reason": "redirect"])
        XCTAssertFalse(model.popoverConcealed)
    }

    func testALandingAScreenLowerInTheStackShowsPopsBackToIt() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/"))
        model.present(URL(string: "https://x.test/agents/1")!, as: .push)
        let agent = model.visible.path[0]
        agent.receive(st("https://x.test/agents/1", "push"))
        model.present(URL(string: "https://x.test/switch")!, as: .popover)
        model.popover!.receive(st("https://x.test/switch", "popover"))
        model.popover!.receive(st("https://x.test/"))
        XCTAssertNil(model.popover)
        XCTAssertTrue(model.visible.path.isEmpty, "back on Home, not Home over the agent with a back arrow to Home")
        XCTAssertNil(model.root.requestedURL, "Home resumes as a pop resumes it; it is not loaded again")
        XCTAssertEqual(agent.requestedURL?.path, "/agents/1", "nothing loads in the agent's screen")
    }

    func testASheetsLandingOnALowerScreenPopsAndClosesTheSheetAtOnce() {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.root.receive(st("https://x.test/agents"))
        model.present(URL(string: "https://x.test/agents/1")!, as: .push)
        model.visible.path[0].receive(st("https://x.test/agents/1", "push"))
        model.present(URL(string: "https://x.test/agents/1/delete")!, as: .sheet)
        model.sheet!.receive(st("https://x.test/agents/1/delete", "sheet"))
        model.sheet!.receive(st("https://x.test/agents/"))
        XCTAssertNil(model.sheet, "the page beneath is already there, so nothing holds the sheet up")
        XCTAssertTrue(model.visible.path.isEmpty)
    }

    func testOneAddressIsOriginPathAndQuery() {
        func u(_ s: String) -> URL { URL(string: s)! }
        XCTAssertTrue(ShellStackModel.sameAddress(u("https://x.test/a/"), u("https://x.test/a#top")))
        XCTAssertTrue(ShellStackModel.sameAddress(u("https://x.test"), u("https://x.test/")))
        XCTAssertFalse(ShellStackModel.sameAddress(u("https://x.test/a?tab=2"), u("https://x.test/a")))
        XCTAssertFalse(ShellStackModel.sameAddress(u("https://y.test/a"), u("https://x.test/a")))
    }

    func testBeneathIsTheRuleALinkWithNoWordPushesBy() {
        func u(_ p: String) -> URL { URL(string: "https://x.test" + p)! }
        XCTAssertTrue(ShellStackModel.isBeneath(u("/agents/9"), u("/agents")))
        XCTAssertTrue(ShellStackModel.isBeneath(u("/agents/9/files"), u("/agents/9")))
        XCTAssertFalse(ShellStackModel.isBeneath(u("/agents/2"), u("/agents/9")))
        XCTAssertFalse(ShellStackModel.isBeneath(u("/agents"), u("/agents/9")))
    }
}

/// Before a page paints, the window wears the last page's
/// `<meta name="theme-color">` (its media variants kept), per origin, else
/// the system background.
@MainActor
final class LaunchColorTests: XCTestCase {
    func testTheBridgeReportsEveryThemeColorWithItsMedia() async throws {
        let s = try await bridgeState("""
        <meta name="theme-color" content="#f5f0e3" media="(prefers-color-scheme: light)">
        <meta name="theme-color" content="#1c1b19" media="(prefers-color-scheme: dark)">
        """)
        XCTAssertEqual(s?.themeColors, [
            ShellThemeColor(media: "(prefers-color-scheme: light)", color: "rgb(245, 240, 227)"),
            ShellThemeColor(media: "(prefers-color-scheme: dark)", color: "rgb(28, 27, 25)")
        ])
    }

    func testTheLastPagesColoursAreKeptPerOriginForTheNextLaunch() {
        let defaults = UserDefaults(suiteName: "launch-color-\(UUID())")!
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.defaults = defaults
        XCTAssertNil(model.rememberedThemeColor, "nothing seen: the system background")
        model.root.receive(["kind": "state", "url": "https://x.test/", "values": [:], "tabs": [], "header": NSNull(),
                            "themeColors": [["media": "(prefers-color-scheme: dark)", "color": "rgb(28, 27, 25)"],
                                            ["color": "rgb(245, 240, 227)"]]])
        let next = ShellStackModel(origin: URL(string: "https://x.test")!)
        next.defaults = defaults
        XCTAssertNotNil(next.rememberedThemeColor)
        XCTAssertNotNil(next.themeColor, "the window's colour before any page reports")
        let other = ShellStackModel(origin: URL(string: "https://y.test")!)
        other.defaults = defaults
        XCTAssertNil(other.rememberedThemeColor, "per origin")
    }

    func testTheSchemesOwnVariantWinsOverOneWithNoMedia() {
        let colors = [ShellThemeColor(color: "#ffffff"), ShellThemeColor(media: "(prefers-color-scheme: dark)", color: "#000000")]
        XCTAssertEqual(ShellStackModel.themeColor(colors, dark: true), "#000000")
        XCTAssertEqual(ShellStackModel.themeColor(colors, dark: false), "#ffffff")
    }
}

/// A phone's title stays between the bar's buttons.
final class TitleWidthTests: XCTestCase {
    func testACompactTitleLeavesRoomForAButtonEitherSide() {
        XCTAssertEqual(ScreenChrome.compactTitleWidth(402), 202)
        XCTAssertEqual(ScreenChrome.compactTitleWidth(200), 120)
    }
}

/// A sheet as tall as its page: the page asks (`shell:sheet` = `fit`), says
/// how tall it is, and the sheet stands at that plus its own bar.
@MainActor
final class SheetFitTests: XCTestCase {
    private func report(_ html: String) async throws -> ShellState {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.webView.loadHTMLString(html, baseURL: URL(string: "https://x.test/attach")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        return try XCTUnwrap(screen.state)
    }

    func testThePageAsksForASheetAsTallAsItselfAndSaysHowTall() async throws {
        let state = try await report("""
        <!doctype html><html><head><meta name="shell:sheet" content="fit"></head>
        <body style="margin:20px 0"><div style="height:100px">Photo library</div></body></html>
        """)
        XCTAssertEqual(state.sheet, "fit")
        XCTAssertEqual(state.height, 140, "the body's height with its margins")
    }

    func testAPageThatGrowsWithNoNodeAddedSaysItsNewHeight() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.webView.loadHTMLString("""
        <!doctype html><html><head><meta name="shell:sheet" content="fit"><style>.hide{display:none}</style></head>
        <body style="margin:0"><div style="height:50px">Files</div><div id="p" class="hide" style="height:80px">Uploading</div></body></html>
        """, baseURL: URL(string: "https://x.test/attach")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(screen.state?.height, 50)
        // A class, which no node's coming or going announces.
        _ = try await screen.webView.evaluateJavaScript("document.getElementById('p').classList.remove('hide'); 1")
        for _ in 0..<200 where screen.state?.height == 50 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(screen.state?.height, 130, "the progress row's height reaches the sheet")
    }

    func testThePagesOwnMarkupSaysItWhereNoMetaCan() async throws {
        let state = try await report("""
        <!doctype html><html><body><main data-shell-sheet="fit">Camera</main></body></html>
        """)
        XCTAssertEqual(state.sheet, "fit")
    }

    func testAPageThatSaysNothingGetsTheFullSheet() async throws {
        let state = try await report("<!doctype html><html><body><p>Files</p></body></html>")
        XCTAssertNil(state.sheet)
        XCTAssertNil(SheetFit.height(sheet: state.sheet, content: state.height, chrome: 104, limit: 778))
    }

    func testAShortPageIsItsHeightAndTheSheetsBar() {
        XCTAssertEqual(SheetFit.height(sheet: "fit", content: 152, chrome: 104, limit: 778), 256)
        XCTAssertEqual(SheetFit.height(sheet: " Fit ", content: 151.5, chrome: 104, limit: 778), 256)
    }

    func testAPageTallerThanTheWindowAllowsScrollsInTheFullSheet() {
        XCTAssertNil(SheetFit.height(sheet: "fit", content: 3060, chrome: 104, limit: 778))
        XCTAssertNil(SheetFit.height(sheet: "fit", content: 674, chrome: 104, limit: 778), "exactly the full sheet is the full sheet")
        XCTAssertEqual(SheetFit.height(sheet: "fit", content: 673, chrome: 104, limit: 778), 777)
    }

    func testAnUnknownValueOrAPageNotYetMeasuredIsTheFullSheet() {
        XCTAssertNil(SheetFit.height(sheet: "medium", content: 152, chrome: 104, limit: 778))
        XCTAssertNil(SheetFit.height(sheet: "", content: 152, chrome: 104, limit: 778))
        XCTAssertNil(SheetFit.height(sheet: "fit", content: nil, chrome: 104, limit: 778))
        XCTAssertNil(SheetFit.height(sheet: "fit", content: 0, chrome: 104, limit: 778))
    }

    func testTheQueryIsADefault() {
        XCTAssertNotNil(ShellQuery.defaults["sheet"])
        XCTAssertTrue(ShellBridge.source(queries: ShellQuery.defaults).contains(#"shell:sheet"#))
    }

    // What stands around the page is the sheet's bar and the home
    // indicator, never the keyboard or the sheet's own slide.
    func testTheChromeIsTheBarAndTheHomeIndicator() {
        XCTAssertEqual(SheetFit.chrome(top: 74, bottom: 34), 108)
        XCTAssertEqual(SheetFit.chrome(top: 74, bottom: -12), 74)
        XCTAssertEqual(SheetFit.height(sheet: "fit", content: 191, chrome: SheetFit.chrome(top: 74, bottom: 34), limit: 820), 299)
    }

    func testASheetWhoseHeightIsKnownOpensAtItAndStaysThere() {
        var settle = SheetFit.Settle(opening: 299)
        XCTAssertEqual(settle.height, 299, "from its first frame: nothing to change while it arrives")
        XCTAssertFalse(settle.ask(299))
        XCTAssertFalse(settle.stand(), "standing still changes nothing it already has")
        XCTAssertEqual(settle.height, 299)
    }

    // Measured in the simulator, a page that reported while its sheet
    // arrived over a keyboard was given 265, 324, 327 and 299 within half
    // a second, and UIKit stood the sheet the whole screen tall with the
    // page at its top. The sheet stays as it opened until it stands still,
    // then changes once.
    func testAPageThatReportsWhileItsSheetArrivesMovesItOnceItHasArrived() {
        var settle = SheetFit.Settle(opening: nil)
        for asked: CGFloat in [265, 324, 327, 299] {
            XCTAssertFalse(settle.ask(asked), "\(asked) asked while arriving")
            XCTAssertNil(settle.height, "the full sheet it opened as")
        }
        XCTAssertTrue(settle.stand())
        XCTAssertEqual(settle.height, 299)
        XCTAssertFalse(settle.ask(299.5), "less than two points is the same height")
        XCTAssertFalse(settle.stand())
        XCTAssertEqual(settle.height, 299)
    }

    // The same sheet closing was asked for 589 and 659 as it slid away.
    func testTheKeyboardOrTheSheetLeavingHoldsItsHeight() {
        var settle = SheetFit.Settle(opening: 299)
        settle.stand()
        settle.move()
        XCTAssertFalse(settle.ask(589))
        XCTAssertFalse(settle.ask(659))
        XCTAssertEqual(settle.height, 299)
        XCTAssertFalse(settle.ask(299))
        XCTAssertFalse(settle.stand(), "back where it was: no change once still")
        XCTAssertEqual(settle.height, 299)
    }

    func testAStillSheetFollowsItsPage() {
        var settle = SheetFit.Settle(opening: 299)
        settle.stand()
        XCTAssertTrue(settle.ask(379), "a progress row appeared")
        XCTAssertEqual(settle.height, 379)
        XCTAssertTrue(settle.ask(nil), "a page that stops asking gets the full sheet")
        XCTAssertNil(settle.height)
        XCTAssertFalse(settle.ask(nil))
    }
}

/// The App Store, played: what a page is answered without one.
final class FakeStorefront: ShellStorefront, @unchecked Sendable {
    var catalog: [ShellProduct] = []
    var buying: ShellBuying = .cancelled
    var entitled: [ShellPurchase] = []
    var fails = false
    var asked: [String] = []
    var finished: [String] = []
    private var saying: AsyncStream<ShellPurchase>.Continuation?
    struct Unreachable: Error {}

    /// A purchase whose finishing is seen.
    func purchase(_ id: String, receipt: String, expires: Date? = nil) -> ShellPurchase {
        ShellPurchase(id: id, receipt: receipt, expires: expires) { [weak self] in
            await MainActor.run { self?.finished.append(id) }
        }
    }

    /// The store says something on its own (a renewal).
    func say(_ purchase: ShellPurchase) { saying?.yield(purchase) }

    @MainActor func products(_ ids: [String]) async throws -> [ShellProduct] {
        if fails { throw Unreachable() }
        return ids.compactMap { id in catalog.first { $0.id == id } }
    }
    @MainActor func buy(_ id: String, account: UUID?) async -> ShellBuying {
        asked.append("buy \(id) \(account?.uuidString ?? "-")")
        return buying
    }
    @MainActor func current(_ ids: [String]?) async -> [ShellPurchase] {
        asked.append("current")
        return entitled.filter { ids?.contains($0.id) ?? true }
    }
    @MainActor func sync() async throws {
        asked.append("sync")
        if fails { throw Unreachable() }
    }
    func manage(from page: WKWebView?) async { asked.append("manage") }
    func updates() -> AsyncStream<ShellPurchase> {
        AsyncStream { self.saying = $0 }
    }
}

/// An extension as the screens see one: its script on the page, its
/// messages routed to it by `kind`, and told when its screen is back.
@MainActor
final class Echo: ShellExtension {
    static let kind = "echo"
    nonisolated static func available(in bundle: Bundle) -> Bool { true }
    static let script = """
    window.shellEcho = { say: function(text) { window.webkit.messageHandlers.shell.postMessage({kind: "echo", text: text}); } };
    """
    private weak var page: WKWebView?
    var heard: [String] = []
    var shownCount = 0
    init(page: WKWebView) { self.page = page }
    func receive(_ message: [String: Any]) {
        heard.append(message["text"] as? String ?? "")
        page?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('shell:echo', {detail: \(String(reflecting: heard.last ?? ""))}))")
    }
    func shown() { shownCount += 1 }
}

@MainActor
final class ExtensionTests: XCTestCase {
    func testAnExtensionIsOnThePageAndHearsItsOwnMessagesOnly() async throws {
        let page = "<!doctype html><html><head></head><body><p>hi</p></body></html>"
        let screen = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [Echo.self])
        screen.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let found = try await screen.webView.evaluateJavaScript("typeof window.shellEcho.say") as? String
        XCTAssertEqual(found, "function", "the extension's object is there before the page's own scripts")
        XCTAssertNil(screen.dictation, "only the extensions the screen was given")

        let echo = try XCTUnwrap(screen.extension(Echo.self))
        screen.receive(["kind": "echo", "text": "hello"])
        screen.receive(["kind": "dictation", "op": "start"])
        XCTAssertEqual(echo.heard, ["hello"], "a message reaches the extension of its kind, and no other")

        screen.setSuspended(true, keepsDictation: false)
        screen.setSuspended(false, keepsDictation: false)
        XCTAssertEqual(echo.shownCount, 1, "told once its screen is back in view")
        screen.setSuspended(false, keepsDictation: true)
        XCTAssertEqual(echo.shownCount, 1, "the whole app coming back is not its screen coming back")
    }

    func testDictationEndsItselfAfterSilenceUnlessThePageSaysOtherwise() {
        XCTAssertEqual(ShellDictation.silence(from: ["op": "start"]), 180, "three minutes without a word, by default")
        XCTAssertEqual(ShellDictation.silence(from: ["op": "start", "silence": 60]), 60)
        XCTAssertEqual(ShellDictation.silence(from: ["op": "start", "silence": 0]), 0, "zero: never")
        XCTAssertEqual(ShellDictation.silence(from: ["op": "start", "silence": -5]), 0)
    }

    func testTheBuiltInExtensionsAreOnWhereTheAppDeclaresWhatTheyNeed() {
        // The test bundle explains no microphone: no dictation.
        XCTAssertTrue(ShellExtensions.builtIn.contains { $0.kind == "dictation" })
        XCTAssertFalse(ShellExtensions.available(in: Bundle(for: Self.self)).contains { $0.kind == "dictation" })
    }

    // MARK: Purchases

    private func purchasesScreen(_ store: FakeStorefront) async throws -> ShellScreen {
        ShellPurchases.store = store
        ShellPurchases.untold = [:]
        ShellPurchases.listen()
        let screen = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [ShellPurchases.self])
        screen.webView.loadHTMLString(
            "<!doctype html><html><head></head><body><script>window.seen = []; addEventListener('shell:purchases', function(e) { if (e.detail.type === 'purchase') seen.push(e.detail.purchase) })</script></body></html>",
            baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        return screen
    }

    private func ask(_ screen: ShellScreen, _ script: String) async throws -> String? {
        try await screen.webView.callAsyncJavaScript("return JSON.stringify(await (\(script)))", contentWorld: .page) as? String
    }

    func testAPageFindsPurchasesOnlyWhereTheAppOffersThem() async throws {
        let page = "<!doctype html><html><head></head><body><p>hi</p></body></html>"
        let off = ShellScreen(origin: URL(string: "https://x.test")!, extensions: [])
        off.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 where off.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let none = try await off.webView.evaluateJavaScript(
            "[typeof window.shellPurchases, document.documentElement.classList.contains('shell-purchases')].join()") as? String
        XCTAssertEqual(none, "undefined,false", "a page in an app that cannot sell sees nothing, as in a browser")

        let on = try await purchasesScreen(FakeStorefront())
        let found = try await on.webView.evaluateJavaScript(
            "[window.shellPurchases.available, document.documentElement.classList.contains('shell-purchases')].join()") as? String
        XCTAssertEqual(found, "true,true")
        XCTAssertTrue(ShellExtensions.builtIn.contains { $0.kind == "purchases" })
    }

    func testAPageAsksWhatTheStoreKnowsOfItsProducts() async throws {
        let store = FakeStorefront()
        store.catalog = [
            ShellProduct(id: "pro.monthly", name: "Pro", description: "Everything", price: "$4.99",
                         period: ShellPeriod(unit: "month", count: 1),
                         intro: .init(kind: "free_trial", period: ShellPeriod(unit: "week", count: 2), price: "Free")),
            ShellProduct(id: "tip", name: "Tip", description: "Thanks", price: "€1,00"),
        ]
        let screen = try await purchasesScreen(store)
        let listed = try await ask(screen, "window.shellPurchases.products(['tip', 'nothing', 'pro.monthly'])")
        let products = try XCTUnwrap(JSONSerialization.jsonObject(with: Data((listed ?? "").utf8)) as? [[String: Any]])
        XCTAssertEqual(products.map { $0["id"] as? String }, ["tip", "pro.monthly"], "an id the store does not know is absent")
        XCTAssertEqual(products[0]["price"] as? String, "€1,00")
        XCTAssertTrue(products[0]["period"] is NSNull, "bought once: no period")
        XCTAssertTrue(products[0]["intro"] is NSNull)
        XCTAssertEqual(products[1]["name"] as? String, "Pro")
        XCTAssertEqual(products[1]["description"] as? String, "Everything")
        XCTAssertEqual(products[1]["period"] as? [String: AnyHashable], ["unit": "month", "count": 1])
        let intro = try XCTUnwrap(products[1]["intro"] as? [String: Any])
        XCTAssertEqual(intro["kind"] as? String, "free_trial")
        XCTAssertEqual(intro["price"] as? String, "Free")
        XCTAssertEqual(intro["period"] as? [String: AnyHashable], ["unit": "week", "count": 2])

        // A store that does not answer is no products, not a promise left waiting.
        store.fails = true
        let unreachable = try await ask(screen, "window.shellPurchases.products(['tip'])")
        XCTAssertEqual(unreachable, "[]")
    }

    func testAPurchaseIsHandedToThePageAsAppleSignedItAndThenFinished() async throws {
        let store = FakeStorefront()
        let screen = try await purchasesScreen(store)
        let expires = Date(timeIntervalSince1970: 1_800_000_000)
        store.buying = .bought(store.purchase("pro.monthly", receipt: "eyJ.signed.jws", expires: expires))
        let account = "0F0E0D0C-0B0A-4908-8706-050403020100"
        let bought = try await ask(screen, "window.shellPurchases.buy('pro.monthly', {account: '\(account)'})")
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: Data((bought ?? "").utf8)) as? [String: Any])
        XCTAssertEqual(answer["status"] as? String, "bought")
        XCTAssertEqual(answer["id"] as? String, "pro.monthly")
        XCTAssertEqual(answer["receipt"] as? String, "eyJ.signed.jws")
        XCTAssertEqual((answer["expires"] as? NSNumber)?.int64Value, 1_800_000_000_000, "milliseconds, as a page's Date counts")
        XCTAssertEqual(store.asked, ["buy pro.monthly \(account)"], "the account goes to the store as a UUID")
        for _ in 0..<40 where store.finished.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(store.finished, ["pro.monthly"], "finished once the page has it")

        store.buying = .cancelled
        let cancelled = try await ask(screen, "window.shellPurchases.buy('pro.monthly')")
        XCTAssertEqual(cancelled, #"{"status":"cancelled"}"#)
        store.buying = .pending
        let pending = try await ask(screen, "window.shellPurchases.buy('pro.monthly')")
        XCTAssertEqual(pending, #"{"status":"pending"}"#)
        store.buying = .failed("No network.")
        let failed = try await ask(screen, "window.shellPurchases.buy('pro.monthly').then(r => [r.status, r.reason])")
        XCTAssertEqual(failed, #"["failed","No network."]"#)

        // An account that is not a UUID never reaches the store.
        store.asked = []
        let wrong = try await ask(screen, "window.shellPurchases.buy('pro.monthly', {account: 'user-7'}).then(r => r.status)")
        XCTAssertEqual(wrong, #""failed""#)
        XCTAssertEqual(store.asked, [])
        XCTAssertEqual(store.finished, ["pro.monthly"], "nothing else was finished")
    }

    func testAPurchaseThePageNeverHeardOfIsNotFinished() async throws {
        let store = FakeStorefront()
        ShellPurchases.store = store
        store.buying = .bought(store.purchase("tip", receipt: "jws"))
        var gone: ShellPurchases? = ShellPurchases(page: WKWebView())
        // The page went while the sheet was up: nobody to hand it to.
        await gone?.answer(["kind": "purchases", "op": "buy", "id": 1, "product": "tip"])
        gone = nil
        XCTAssertEqual(store.finished, [], "the App Store offers it again")
    }

    func testAPageAsksWhatTheCustomerHasAndRestoresIt() async throws {
        let store = FakeStorefront()
        store.entitled = [store.purchase("pro.monthly", receipt: "jws-1", expires: Date(timeIntervalSince1970: 2)),
                          store.purchase("lifetime", receipt: "jws-2")]
        let screen = try await purchasesScreen(store)
        let mine = try await ask(screen, "window.shellPurchases.current(['lifetime', 'other']).then(r => r.map(p => [p.id, p.receipt, p.expires]))")
        XCTAssertEqual(mine, #"[["lifetime","jws-2",null]]"#, "among the ids asked for")
        let all = try await ask(screen, "window.shellPurchases.current().then(r => r.map(p => p.id + ':' + p.expires))")
        XCTAssertEqual(all, #"["pro.monthly:2000","lifetime:null"]"#, "with no ids, all of it")
        XCTAssertFalse(store.asked.contains("sync"))

        let restored = try await ask(screen, "window.shellPurchases.restore().then(r => r.map(p => p.id))")
        XCTAssertEqual(restored, #"["pro.monthly","lifetime"]"#)
        XCTAssertEqual(store.asked.suffix(2), ["sync", "current"], "the App Store is asked afresh first")
        // Signing in cancelled: what the device knows is still the answer.
        store.fails = true
        let offline = try await ask(screen, "window.shellPurchases.restore(['lifetime']).then(r => r.map(p => p.id))")
        XCTAssertEqual(offline, #"["lifetime"]"#)
        XCTAssertEqual(store.finished, [], "what is only read is not finished")

        let managed = try await ask(screen, "window.shellPurchases.manage()")
        XCTAssertEqual(managed, "true")
        XCTAssertEqual(store.asked.last, "manage")
    }

    func testWhatTheStoreSaysOnItsOwnReachesAPageThatAskedAboutPurchases() async throws {
        let store = FakeStorefront()
        let screen = try await purchasesScreen(store)
        // Nobody has asked yet: kept, and not finished.
        store.say(store.purchase("pro.monthly", receipt: "renewed-1", expires: Date(timeIntervalSince1970: 5)))
        for _ in 0..<40 where ShellPurchases.untold.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(ShellPurchases.untold.keys.sorted(), ["pro.monthly"])
        XCTAssertEqual(store.finished, [])
        let before = try await screen.webView.evaluateJavaScript("seen.length") as? Int
        XCTAssertEqual(before, 0, "a page that never asked about purchases is told nothing")

        // The page asks: it hears what waited, and what comes after.
        _ = try await ask(screen, "window.shellPurchases.current()")
        for _ in 0..<40 where store.finished.count < 1 { try await Task.sleep(for: .milliseconds(25)) }
        store.say(store.purchase("pro.monthly", receipt: "renewed-2", expires: Date(timeIntervalSince1970: 9)))
        for _ in 0..<40 where store.finished.count < 2 { try await Task.sleep(for: .milliseconds(25)) }
        let seen = try await screen.webView.evaluateJavaScript("seen.map(function(p) { return [p.id, p.receipt, p.expires].join(':') }).join('|')") as? String
        XCTAssertEqual(seen, "pro.monthly:renewed-1:5000|pro.monthly:renewed-2:9000")
        XCTAssertEqual(store.finished, ["pro.monthly", "pro.monthly"], "each finished once a page heard it")
        XCTAssertTrue(ShellPurchases.untold.isEmpty)
    }

    func testAnOpThisAppDoesNotKnowIsStillAnswered() async throws {
        let screen = try await purchasesScreen(FakeStorefront())
        let heard = try await screen.webView.callAsyncJavaScript("""
            return await new Promise(function(resolve) {
              addEventListener("shell:purchases", function(e) { resolve([e.detail.type, e.detail.op, e.detail.id].join()) });
              window.webkit.messageHandlers.shell.postMessage({kind: "purchases", op: "gift", id: 41});
            });
            """, contentWorld: .page) as? String
        XCTAssertEqual(heard, "unknown,gift,41")
    }

    #if canImport(StoreKit)
    func testTheStoresWordsBecomeTheWiresWords() {
        XCTAssertEqual([.day, .week, .month, .year].map(ShellPeriod.unit), ["day", "week", "month", "year"])
        XCTAssertEqual(ShellProduct.Intro.kind(.freeTrial), "free_trial")
        XCTAssertEqual(ShellProduct.Intro.kind(.payAsYouGo), "pay_as_you_go")
        XCTAssertEqual(ShellProduct.Intro.kind(.payUpFront), "pay_up_front")
    }
    #endif

    func testAPurchaseIsOfferedByAnAppTheStoreCanKnow() throws {
        // The test runner is no app: nothing here reaches the App Store.
        XCTAssertFalse(ShellPurchases.available(in: .main))
        XCTAssertFalse(ShellPurchases.available(in: Bundle(for: Self.self)))
        XCTAssertNil(ShellScreen(origin: URL(string: "https://x.test")!).extension(ShellPurchases.self))
        XCTAssertFalse(ShellPurchases.available(in: Bundle(path: NSTemporaryDirectory())!), "no bundle identifier: nothing the App Store knows it by")
        #if os(macOS)
        // An app with an identifier is offered it.
        let app = try XCTUnwrap(Bundle(path: "/System/Applications/Calculator.app"))
        XCTAssertTrue(ShellPurchases.available(in: app))
        #endif
    }

    #if os(macOS)
    @MainActor
    func testLocalFilePreviewIsRestrictedToThePagesOwnBlobs() {
        let origin = URL(string: "https://x.test")!
        let id = UUID().uuidString
        let address = "blob:https://x.test/" + id
        XCTAssertEqual(ShellScreen.localPreview(["local": address], origin: origin)?.absoluteString, address)
        for raw in ["file:///tmp/a", "https://x.test/" + id, "blob:https://other.test/" + id,
                    "blob:https://x.test:8080/" + id, "blob:null/" + id] {
            XCTAssertNil(ShellScreen.localPreview(["local": raw], origin: origin))
        }
    }
    #endif

    #if os(macOS)
    @MainActor
    func testPicturePanelUsesTheSourceDisplaysVisibleArea() {
        for visible in [CGRect(x: 0, y: 42, width: 1280, height: 800),
                        CGRect(x: -1920, y: -160, width: 1920, height: 1031),
                        CGRect(x: 1440, y: 60, width: 980, height: 1700)] {
            let frame = ShellPreview.pictureFrame(in: visible)
            XCTAssertTrue(visible.contains(frame))
            XCTAssertEqual(frame.midX, visible.midX)
            XCTAssertEqual(frame.midY, visible.midY)
            XCTAssertEqual(frame.width, visible.width * 0.85, accuracy: 1)
            XCTAssertEqual(frame.height, visible.height * 0.85, accuracy: 1)
        }
    }
    #endif

    @MainActor
    func testPreviewProgressUsesResponseBytesWhenWebKitHasNoTotal() {
        XCTAssertEqual(ShellPreview.Fetch.fraction(completed: 32, total: -1, expected: 128), 0.25)
        XCTAssertEqual(ShellPreview.Fetch.fraction(completed: 32, total: 64, expected: 128), 0.5)
        XCTAssertNil(ShellPreview.Fetch.fraction(completed: 32, total: -1, expected: -1))
        XCTAssertEqual(ShellPreview.Fetch.fraction(completed: 130, total: 0, expected: 128), 1)
    }

    func testFilesToLookAtAreTheAppsOwnAndOpenAtTheOnePressed() {
        let origin = URL(string: "https://x.test")!
        let message: [String: Any] = [
            "kind": "preview",
            "files": ["https://x.test/a.png", "https://elsewhere.test/b.png", "https://x.test/c.png"],
            "at": 2,
        ]
        let (files, at) = ShellScreen.previewFiles(message, origin: origin)
        XCTAssertEqual(files.map(\.path), ["/a.png", "/c.png"])
        XCTAssertEqual(at, 1)
        // The one pressed is somebody else's: nothing is shown.
        var other = message
        other["at"] = 1
        XCTAssertTrue(ShellScreen.previewFiles(other, origin: origin).0.isEmpty)
        XCTAssertTrue(ShellScreen.previewFiles(message, origin: nil).0.isEmpty)
    }

    /// A wide Mac window's split showed a push as a column of its own, and
    /// a pop left the column standing over a root gone from the window: the
    /// app stuck on the popped page until it was quit. The split's stack is
    /// made again for every path.
    func testASplitsStackIsMadeAgainForEveryPath() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let stack = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellStack.swift"), encoding: .utf8)
        XCTAssertTrue(stack.contains("stack.id(lane.path.map(ObjectIdentifier.init))"))
    }

    /// The newest host of a web view takes it, and SwiftUI makes hosts it
    /// never shows: an iPad's split left its main column white, its page
    /// saying it was hidden, after the right column was closed. A host on
    /// screen takes its web view back from one that is not.
    func testAHostOnScreenTakesItsWebViewBack() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let screen = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellScreen.swift"), encoding: .utf8)
        XCTAssertTrue(screen.contains("guard window != nil, web.superview !== self, web.superview?.window == nil else { return }"))
        XCTAssertTrue(screen.contains("public override func didMoveToWindow() {\n        super.didMoveToWindow()\n        reclaim()"))
    }

    /// A phone's drawer, slid away, stays in the window: taken out, WebKit
    /// counted its page as in the background and iOS ended it first, and
    /// the screen gone back to most came back white.
    func testAPhonesDrawerStaysInTheWindowWhenShut() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let stack = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellStack.swift"), encoding: .utf8)
        XCTAssertFalse(stack.contains("if shift > 0, let drawer = lane.drawer {"))
        let travel = try XCTUnwrap(stack.components(separatedBy: ".offset(x: shift - drawerWidth)").dropFirst().first)
        let drawer = try XCTUnwrap(travel.components(separatedBy: ".allowsHitTesting(shift > 0)").first)
        XCTAssertTrue(drawer.contains(".clipShape(DrawerClip(top: safeArea.top, bottom: safeArea.bottom))"))
        let edge = try XCTUnwrap(drawer.components(separatedBy: ".clipShape(DrawerClip(top: safeArea.top, bottom: safeArea.bottom))").dropFirst().first)
        XCTAssertTrue(edge.contains("drawer.canvasColor(fallback: model.themeColor)"), "paint the drawer’s colour outside the content clip")
        XCTAssertTrue(edge.contains(".frame(width: safeArea.leading)"))
        XCTAssertTrue(edge.contains(".offset(x: -safeArea.leading)"))
        XCTAssertTrue(edge.contains(".opacity(min(1, shift / safeArea.leading))"), "leave the main page uncovered when shut")
        XCTAssertTrue(edge.contains(".allowsHitTesting(false)"))
        XCTAssertFalse(drawer.contains(".clipped()"), "a rectangular safe-area clip cuts off the page at both ends")
        XCTAssertTrue(stack.contains(".allowsHitTesting(shift > 0)"))
        XCTAssertTrue(stack.contains(".accessibilityHidden(shift == 0)"))
    }

    func testDrawerClipPreservesVerticalBleedAndHorizontalBounds() {
        let portrait = CGRect(x: 0, y: 62, width: 440, height: 860)
        XCTAssertEqual(DrawerClip(top: 62, bottom: 34).path(in: portrait).boundingRect,
                       CGRect(x: 0, y: 0, width: 440, height: 956))
        let landscape = CGRect(x: 62, y: 0, width: 832, height: 419)
        XCTAssertEqual(DrawerClip(top: 0, bottom: 21).path(in: landscape).boundingRect,
                       CGRect(x: 62, y: 0, width: 832, height: 440))
        XCTAssertEqual(DrawerClip(top: 0, bottom: 0).path(in: portrait).boundingRect, portrait)
    }

    /// The bar is the platform's, never the page's: an app could once have
    /// an iPad's page draw its own top (0.35.6 and earlier, `widePageChrome`,
    /// where the inspector's button then had no bar to stand in) or a Mac's
    /// page draw its own title under a bar with no background
    /// (`pageUnderBar`, its title measured into place against the page's
    /// columns). Neither can be asked for: every window the app opens draws
    /// its bar, and its title, once, at the leading edge of a wide one.
    func testTheBarAndItsTitleAreTheShellsOnEveryWindow() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try ["ShellStack", "ShellScreen", "ShellBridge", "ShellConfiguration", "ShellState"].map {
            try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/\($0).swift"), encoding: .utf8)
        }.joined()
        for gone in ["widePageChrome", "pageUnderBar", "__lvShellPageWide", "__lvShellTitleInPage",
                     "shell-page-title", "data-shell-title-drawn", "sidebarEdge", "--shell-inset-leading"] {
            XCTAssertFalse(source.contains(gone), gone)
        }
        let stack = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellStack.swift"), encoding: .utf8)
        XCTAssertTrue(stack.contains(".toolbar(removing: titleLeads ? .title : nil)"))
        XCTAssertTrue(stack.contains("titleLeads ? .topBarLeading : .principal"))
        XCTAssertTrue(stack.contains("ToolbarItem(placement: titlePlacement) { titleControl }"))
        // A root with no header has the bar too, once its page has spoken
        // (not from the first frame: an iPad's middle column came out white).
        XCTAssertTrue(stack.contains("pushed || header != nil || screen.state != nil"))
        // Every item the page declares stands in a wide window's toolbar.
        XCTAssertTrue(stack.contains("(model.wideLayout || item.wideOnly != true)"))
    }

    func testALookTakesTheFilesNearestTheOnePressed() {
        let urls = (0..<100).map { URL(string: "https://x.test/\($0).png")! }
        let (near, at) = ShellPreview.nearest(urls, to: 90)
        XCTAssertEqual(near.count, ShellPreview.most)
        XCTAssertEqual(near[at], urls[90])
        let (start, first) = ShellPreview.nearest(urls, to: 0)
        XCTAssertEqual(start[first], urls[0])
        let (few, same) = ShellPreview.nearest(Array(urls.prefix(3)), to: 2)
        XCTAssertEqual(few.count, 3)
        XCTAssertEqual(same, 2)
    }

    /// A server known by its own certificate refused every file Quick Look
    /// asked for (0.34.0, and 0.34.1 through a relay, outside the app's
    /// allowance for web content): the files are now the web view's own
    /// downloads, answered as its pages are.
    func testAFileToLookAtIsTheWebViewsOwnDownloadAnsweredAsItsPagesAre() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let preview = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellPreview.swift"), encoding: .utf8)
        XCTAssertTrue(preview.contains("webView.startDownload(using: URLRequest(url: url))"))
        XCTAssertFalse(preview.contains("URLSession("))
        let screen = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellScreen.swift"), encoding: .utf8)
        XCTAssertTrue(screen.contains("await self?.answer(challenge)"))
    }

    func testAFileToLookAtKeepsItsPlaceInThePage() {
        let message: [String: Any] = [
            "kind": "preview",
            "files": ["https://x.test/a.png", "https://x.test/b.png", "https://x.test/c.png"],
            "frames": [[10.0, 20.0, 100.0, 80.0], [0.0, 0.0, 0.0, 0.0], [1.0, 2.0]],
            "at": 0,
        ]
        let frames = ShellScreen.previewFrames(message)
        XCTAssertEqual(frames[URL(string: "https://x.test/a.png")!], CGRect(x: 10, y: 20, width: 100, height: 80))
        // One with no size, or not four numbers, has no place.
        XCTAssertEqual(frames.count, 1)
        XCTAssertTrue(ShellScreen.previewFrames(["files": ["https://x.test/a.png"]]).isEmpty)
    }
}

final class DictationCueTests: XCTestCase {
    /// Dictation's end is heard only when the person ended it: a phone's
    /// power button heard a tone nobody could place (2026-12-13). And a
    /// session that follows the person to another page ticks, from the app
    /// (a page's own sound mid-session can take the microphone).
    @MainActor func testDictationsEndIsHeardOnlyByHandAndASwitchTicks() throws {
        XCTAssertTrue(ShellDictation.byHand("stopped"))
        XCTAssertTrue(ShellDictation.byHand("cancelled"))
        for quiet in ["asleep", "silence", "taken", "restarted", "error"] {
            XCTAssertFalse(ShellDictation.byHand(quiet), quiet)
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/Extensions/Dictation/ShellDictation.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("guard endHeard else { break }"))
        XCTAssertTrue(source.contains("if state == .listening { Self.cueSwitch() }"))
        let page = try String(contentsOf: root.appendingPathComponent("elixir/priv/static/dictation.js"), encoding: .utf8)
        XCTAssertTrue(page.contains("finish(e.reason)"))
    }
}

/// A tap on a file to look at opens one look, at once: on a slow link a
/// phone opened a viewer for every tap made while the file came, and none
/// until it was in (0.36.2 and earlier).
@MainActor
final class OneLookTests: XCTestCase {
    /// A server that takes every request and never answers: a link so slow
    /// a look stays opening.
    final class Silent: @unchecked Sendable {
        let listener: NWListener
        var held: [NWConnection] = []
        var port: UInt16 { listener.port?.rawValue ?? 0 }
        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [unowned self] connection in
                self.held.append(connection)
                connection.start(queue: .main)
            }
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.start(queue: .global())
            _ = ready.wait(timeout: .now() + 5)
        }
    }

    func testOneLookAtATimeAndEveryWayItEndsLetsTheNextBegin() async throws {
        let server = try Silent()
        defer { server.listener.cancel() }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        #if os(macOS)
        let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = web
        #endif
        defer { ShellPreview.current?.close() }
        // A PDF: it waits for its file, so the look stays opening.
        let files = (0..<3).map { URL(string: "http://127.0.0.1:\(server.port)/\($0).pdf")! }

        XCTAssertTrue(ShellPreview.show(files, at: 0, from: web))
        let first = try XCTUnwrap(ShellPreview.current)
        XCTAssertEqual(first.phase, .opening)
        // More taps, on it or another, while it opens: nothing more.
        XCTAssertFalse(ShellPreview.show(files, at: 0, from: web))
        XCTAssertFalse(ShellPreview.show(files, at: 2, from: web))
        XCTAssertTrue(ShellPreview.current === first)

        // The page moving on lets it go, and the next tap opens.
        ShellPreview.pageMoved(web)
        XCTAssertNil(ShellPreview.current)
        XCTAssertEqual(first.phase, .closed)
        XCTAssertTrue(ShellPreview.show(files, at: 1, from: web))
        let second = try XCTUnwrap(ShellPreview.current)

        // Another page's moving on is not this one's.
        ShellPreview.pageMoved(WKWebView())
        XCTAssertTrue(ShellPreview.current === second)

        // Closed (the viewer swiped away): cleared, and the file stops.
        second.close()
        XCTAssertNil(ShellPreview.current)

        // Its screen not in a window: there is nowhere to open, and it ends.
        let away = WKWebView()
        XCTAssertTrue(ShellPreview.show(files, at: 0, from: away))
        for _ in 0..<100 where ShellPreview.current != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(ShellPreview.current, "a look with nowhere to open ends")
        XCTAssertTrue(ShellPreview.show(files, at: 0, from: web), "and the next tap opens")
        ShellPreview.current?.close()
    }

    /// A look's folder from a run that ended with its viewer open goes with
    /// the first look of the next.
    func testFoldersLeftBehindGoWithTheFirstLook() throws {
        let left = FileManager.default.temporaryDirectory
            .appendingPathComponent(ShellPreview.folderPrefix + "left-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        ShellPreview.sweepAgain()
        ShellPreview.sweep()
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
    }

    /// On an iPhone or iPad the viewer opens at once, with the picture the
    /// page drew, before the file is asked for, and nothing is drawn over
    /// the page while it comes.
    func testAPictureOpensAtOnceAsThePageDrewIt() throws {
        let bytes = Data([1, 2, 3])
        let message: [String: Any] = [
            "kind": "preview",
            "files": ["https://x.test/a.png", "https://x.test/b"],
            "picture": true, "shown": "https://x.test/b-small.png",
            "bytes": bytes.base64EncodedString(), "type": "image/png",
        ]
        let shown = ShellScreen.previewShown(message)
        XCTAssertEqual(shown.bytes, bytes)
        XCTAssertEqual(shown.type, "image/png")
        XCTAssertEqual(shown.url, URL(string: "https://x.test/b-small.png"))
        XCTAssertTrue(shown.picture)
        // A link to a file: nothing of it on the page.
        let file = ShellScreen.previewShown(["files": ["https://x.test/a.pdf"], "picture": false])
        XCTAssertNil(file.bytes)
        XCTAssertFalse(file.picture)

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let preview = try String(contentsOf: root.appendingPathComponent("Sources/Hyperkit/ShellPreview.swift"), encoding: .utf8)
        // Without the page's bytes, WebKit's own drawing of its place: no request.
        XCTAssertTrue(preview.contains("webView.takeSnapshot(configuration: configuration)"))
        // The viewer is up before a picture's file is asked for. (Only a
        // link, with no picture to open on, gives its file a moment first.)
        let opening = try XCTUnwrap(preview.range(of: "fileprivate func openAtOnce("))
        let presented = try XCTUnwrap(preview.range(of: "top.present(viewer, animated: false)", range: opening.upperBound..<preview.endIndex))
        let fetched = try XCTUnwrap(preview.range(of: "            first = await Fetch.file(", range: opening.upperBound..<preview.endIndex))
        XCTAssertLessThan(presented.lowerBound, fetched.lowerBound)
        XCTAssertTrue(preview.contains("if drawn == nil, !shown.picture {"))
        // Nothing is drawn over the page's picture, on any platform.
        XCTAssertFalse(preview.contains("ShellPreviewRing"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/Hyperkit/ShellPreviewRing.swift").path))
        // A cancelled file makes no folder again.
        XCTAssertTrue(preview.contains("if stopped { return nil }"))
        // The page declares nothing: the old attribute is gone from the bridge.
        let bridge = ShellBridge.source(queries: [:])
        XCTAssertFalse(bridge.contains("data-shell=\"preview\""))
        XCTAssertTrue(bridge.contains("function lookable(img)"))
    }

    #if os(iOS)
    /// The file takes the place of what the page drew, and the files beside
    /// it join the row with the one in view kept in view.
    func testTheFileTakesThePlaceOfWhatThePageDrew() throws {
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("look-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { _ in }.pngData()!.write(to: url)
            return url
        }
        let picture = ShellPictureViewer.Picture(drawn: drawn)
        let viewer = ShellPictureViewer(pictures: [picture], at: 0) { _ in nil }
        viewer.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewer.view.layoutIfNeeded()
        XCTAssertTrue(picture.coming)
        viewer.progress(0.5, of: picture)
        XCTAssertEqual(picture.fraction, 0.5)
        let full = try file("a.png")
        viewer.arrived(full, for: picture)
        XCTAssertEqual(picture.file, full)
        XCTAssertFalse(picture.coming)
        viewer.add(before: [.init(file: try file("b.png"))], after: [.init(file: try file("c.png"))])
        XCTAssertEqual(viewer.pictures.count, 3)
        XCTAssertEqual(viewer.index, 1)
        XCTAssertTrue(viewer.pictures[viewer.index] === picture)

        let lost = ShellPictureViewer.Picture(drawn: drawn)
        viewer.failed(lost)
        XCTAssertTrue(lost.failed)
        XCTAssertNil(lost.file, "what the page drew stays")
    }
    #endif
}

/// A page on its way with nothing of it in view: a quick answer shows only
/// the page, a slow one the platform's indicator after a beat, and a long
/// one a line saying it is still coming. Never a blank that reads as stuck.
final class SlowLoadTests: XCTestCase {
    func testABlankIsSaidAfterABeatAndInWordsAfterAWhile() {
        XCTAssertEqual(SlowLoad.stage(after: .milliseconds(200)), .quiet, "a quick page shows nothing before it")
        XCTAssertEqual(SlowLoad.stage(after: .milliseconds(700)), .indicator)
        XCTAssertEqual(SlowLoad.stage(after: .seconds(3)), .indicator)
        XCTAssertEqual(SlowLoad.stage(after: .seconds(6)), .words)
        XCTAssertLessThanOrEqual(SlowLoad.beat, .seconds(1), "past a second a blank reads as stuck")
    }
}

/// The bridge's messages say what the app reads, and the app reads what
/// they say (#76).
@MainActor
final class BridgeMessageTests: XCTestCase {
    private func load(_ body: String, at url: String) async throws -> (ShellScreen, () -> [ShellScreenEvent]) {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        var events: [ShellScreenEvent] = []
        screen.onEvent = { _, e in events.append(e) }
        screen.webView.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: URL(string: url)!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNotNil(screen.state)
        return (screen, { events })
    }

    private func fingerDown(on id: String, in screen: ShellScreen) async throws {
        _ = try await screen.webView.evaluateJavaScript("""
        document.getElementById('\(id)').dispatchEvent(new PointerEvent('pointerdown', {bubbles: true, button: 0})); 1
        """)
    }

    /// A finger on a link a tap would push warms it: one that says `push`,
    /// and a deeper one with no word. One that a tap loads in place does not.
    func testAFingerOnALinkATapWouldPushWarmsItSaidOrNot() async throws {
        let (screen, events) = try await load("""
        <a id="up" href="/settings">Settings</a>
        <a id="inline" href="/threads/8" data-shell="inline">Eight</a>
        <a id="deep" href="/threads/7">Seven</a>
        <a id="said" href="/agents" data-shell="push">Agents</a>
        """, at: "https://x.test/threads")
        for id in ["up", "inline", "deep", "said"] { try await fingerDown(on: id, in: screen) }
        try await Task.sleep(for: .milliseconds(200))
        let warmed = events().compactMap { e -> String? in
            if case .prewarm(let url) = e { return url.path }
            return nil
        }
        XCTAssertEqual(warmed, ["/threads/7", "/agents"])
        screen.stop()
    }

    /// A window link has no preview, so it is not held: no callout, and no
    /// press for the app to drop.
    func testAWindowLinkIsNotHeld() async throws {
        let (screen, _) = try await load("""
        <a id="window" href="/agents/9" data-shell="window">Nine</a>
        <a id="push" href="/agents/8" data-shell="push">Eight</a>
        """, at: "https://x.test/agents")
        let css = try await screen.webView.evaluateJavaScript(
            "Array.prototype.map.call(document.querySelectorAll('style'), function(s) { return s.textContent; }).join(' ')") as? String
        XCTAssertFalse(css?.contains("data-shell=\"window\"") ?? true, "no callout for a window link")
        XCTAssertTrue(css?.contains("a[data-shell=\"push\"]") ?? false)
        try await fingerDown(on: "window", in: screen)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(screen.pressed)
        try await fingerDown(on: "push", in: screen)
        let pressed = await eventually { screen.pressed != nil }
        XCTAssertTrue(pressed)
        XCTAssertEqual(screen.pressed?.url.path, "/agents/8")
        screen.stop()
    }

    /// An action is its name: the bridge sends nothing else, and the app
    /// reads nothing else from it.
    func testAnActionIsItsNameAlone() {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        var heard: (String, [String: String])?
        screen.onEvent = { _, e in if case .action(let name, let params) = e { heard = (name, params) } }
        screen.receive(["kind": "action", "name": "refresh", "href": "/x", "status": "ok", "then": "close"])
        XCTAssertEqual(heard?.0, "refresh")
        XCTAssertEqual(heard?.1, [:])
    }
}
