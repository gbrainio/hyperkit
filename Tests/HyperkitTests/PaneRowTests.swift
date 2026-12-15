import XCTest
import WebKit
@testable import Hyperkit

/// A row picked in a split's sidebar is for the main pane beside it
/// (protocol section 3, "Where a pane's links go"). The same page shown in
/// part (`data-shell-pane` with no value) contains the sidebar it shows,
/// and on a Mac, which is always wide, its rows were kept in place as the
/// main page's are: the row loaded in the pane (#73).
@MainActor
final class PaneRowTests: XCTestCase {
    private let page = """
    <!doctype html><html><body>
    <aside data-shell-sidebar data-shell-pane>
      <a id="sibling" href="/threads/8">Eight</a>
      <a id="patch" href="/threads/9" data-phx-link="patch">Nine</a>
      <a id="inline" href="/threads/10" data-shell="inline">Ten</a>
    </aside>
    <main><a id="other" href="/settings">Settings</a></main>
    </body></html>
    """

    /// A split whose sidebar is the main page shown in part, its pane's
    /// document loaded and told it is a sidebar pane.
    private func split() async throws -> (ShellStackModel, ShellScreen) {
        let model = ShellStackModel(origin: URL(string: "https://x.test")!)
        model.wideLayout = true
        model.root.receive(["kind": "state", "url": "https://x.test/threads/7", "values": [:], "tabs": [], "header": NSNull(),
                            "panes": ["sidebar": "https://x.test/threads/7"]])
        let sidebar = try XCTUnwrap(model.lanes[0].drawer)
        XCTAssertEqual(sidebar.pane, "sidebar")
        sidebar.webView.loadHTMLString(page, baseURL: URL(string: "https://x.test/threads/7")!)
        var marked = false
        for _ in 0..<200 where !marked {
            try await Task.sleep(for: .milliseconds(25))
            marked = (try? await sidebar.webView.evaluateJavaScript(
                "document.documentElement.classList.contains('shell-pane-sidebar')") as? Bool) ?? false
        }
        XCTAssertTrue(marked, "the pane's page is told it is the sidebar")
        return (model, sidebar)
    }

    private func click(_ id: String, in screen: ShellScreen) async throws {
        _ = try await screen.webView.evaluateJavaScript("document.getElementById('\(id)').click(); 1")
    }

    func testARowInASamePageSidebarPaneTakesTheMainPane() async throws {
        let (model, sidebar) = try await split()
        try await click("sibling", in: sidebar)
        let moved = await eventually { model.root.requestedURL?.path == "/threads/8" }
        XCTAssertTrue(moved, "the main pane took the row")
        XCTAssertTrue(model.lanes[0].path.isEmpty, "in place, not a push over it")
        XCTAssertTrue(model.lanes[0].drawer === sidebar)
        XCTAssertEqual(sidebar.webView.url?.path, "/threads/7", "the sidebar stays the page it was")

        // A row that is a patch is the main pane's too.
        try await click("patch", in: sidebar)
        let patched = await eventually { model.root.requestedURL?.path == "/threads/9" }
        XCTAssertTrue(patched)
        model.stop()
    }

    func testALinkThatIsNoRowOrSaysInlineStaysInThePane() async throws {
        let (model, sidebar) = try await split()
        let main = model.root.requestedURL
        var heard: [ShellPresentation] = []
        let was = sidebar.onEvent
        sidebar.onEvent = { s, e in
            if case .navigate(_, let present, _) = e { heard.append(present) }
            was?(s, e)
        }
        try await click("inline", in: sidebar)
        try await click("other", in: sidebar)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(heard.isEmpty, "the pane's own: no word for the app")
        XCTAssertEqual(model.root.requestedURL, main, "the main pane did not move")
        model.stop()
    }

    /// The main page, wide, still keeps a row of its own sidebar in place.
    func testTheMainPagesOwnRowStaysInPlace() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        var heard: [ShellPresentation] = []
        screen.onEvent = { _, e in if case .navigate(_, let present, _) = e { heard.append(present) } }
        screen.webView.loadHTMLString("""
        <!doctype html><html><body><aside data-shell-sidebar><a id="deep" href="/threads/7/8">Eight</a></aside></body></html>
        """, baseURL: URL(string: "https://x.test/threads/7")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        let wide = try await screen.webView.evaluateJavaScript("!matchMedia('(max-width: 767px)').matches || window.__lvShellAlwaysWide === true") as? Bool
        try XCTSkipUnless(wide == true, "a wide window only")
        try await click("deep", in: screen)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(heard.isEmpty, "a row of the page's own sidebar is selected in place, not pushed")
        screen.stop()
    }
}
