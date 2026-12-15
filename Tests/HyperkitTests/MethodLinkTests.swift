import XCTest
import WebKit
@testable import Hyperkit

/// A link that names a method (`data-method`, or any `data-*-method`) is a
/// page script's, and is never pushed for going deeper: a pushed screen
/// loads it with a GET. No one framework's attribute is named.
@MainActor
final class MethodLinkTests: XCTestCase {
    func testADeeperLinkThatNamesAMethodIsLeftToThePage() async throws {
        let screen = ShellScreen(origin: URL(string: "https://x.test")!)
        screen.webView.loadHTMLString("""
            <!doctype html><html><body>
            <a id="plain" href="/threads/7">Thread</a>
            <a id="method" href="/threads/7/archive" data-method="delete">Archive</a>
            <a id="turbo" href="/threads/7/archive" data-turbo-method="delete">Archive</a>
            <a id="other" href="/threads/7/archive" data-any-script-method="post">Archive</a>
            <a id="near" href="/threads/7/archive" data-methods="x">Archive</a>
            </body></html>
            """, baseURL: URL(string: "https://x.test/threads")!)
        for _ in 0..<200 where screen.state == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNotNil(screen.state, "the bridge is running")
        // On the window in the capture phase, after the bridge's own: was the
        // click taken over? Then stop it here, so nothing leaves the test page.
        // A same-origin link is held until its type is known (ShellLook) and
        // clicked again, so the answers come in a moment later.
        _ = try await screen.webView.evaluateJavaScript("""
            window.taken = {};
            addEventListener("click", function(e) { taken[e.target.id] = e.defaultPrevented; e.preventDefault(); }, true);
            ["plain", "method", "turbo", "other", "near"].forEach(function(id) { document.getElementById(id).click(); });
            1
            """)
        var taken: String?
        for _ in 0..<200 {
            taken = try await screen.webView.evaluateJavaScript("JSON.stringify(taken)") as? String
            if taken?.components(separatedBy: ":").count == 6 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let seen = try JSONDecoder().decode([String: Bool].self, from: Data(XCTUnwrap(taken).utf8))
        XCTAssertEqual(seen["plain"], true, "a deeper link with no word is pushed")
        XCTAssertEqual(seen["method"], false)
        XCTAssertEqual(seen["turbo"], false)
        XCTAssertEqual(seen["other"], false, "any data-*-method, whoever reads it")
        XCTAssertEqual(seen["near"], true, "only a name that ends in -method")
    }

    func testTheRuleNamesNoFramework() {
        let bridge = ShellBridge.source(queries: [:])
        XCTAssertTrue(bridge.contains(#"/^data-([a-z0-9-]+-)?method$/"#))
        XCTAssertFalse(bridge.contains("turbo"))
    }
}
