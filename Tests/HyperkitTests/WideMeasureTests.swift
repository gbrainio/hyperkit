import XCTest
import WebKit
@testable import Hyperkit

/// A window is wide by one measure, the app's layout and the page's
/// classes alike: a Mac's always, an iPhone's never, an iPad's from 768
/// points, where the page's own `max-width: 767px` stops matching. The
/// app followed the size class, so an iPad window of regular width under
/// 768 (a mini held upright, 744) drew a wide window's chrome around a page
/// marked `shell-native`.
@MainActor
final class WideMeasureTests: XCTestCase {
    /// The classes a page gets in a web view this wide on this device, from
    /// the script an app's screen adds at the document's start.
    private func marks(width: CGFloat, device: ShellDevice) async throws -> (native: Bool, panes: Bool) {
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(
            source: ShellScreen.widthRule(for: device) + ShellScreen.markScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 600), configuration: config)
        web.loadHTMLString("<!doctype html><html><body><p>hi</p></body></html>", baseURL: URL(string: "https://x.test/a")!)
        for _ in 0..<200 {
            // Not about:blank, which is complete before the page starts.
            if try await web.evaluateJavaScript("document.readyState == 'complete' && location.host") as? String == "x.test" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let read = try await web.evaluateJavaScript(
            "[innerWidth, document.documentElement.classList.contains('shell-native'), document.documentElement.classList.contains('shell-panes')].join()"
        ) as? String
        let parts = (read ?? "").split(separator: ",")
        XCTAssertEqual(parts.first.flatMap { Double($0) }, Double(width), "the page is as wide as its window")
        return (parts.dropFirst().first == "true", parts.dropFirst(2).first == "true")
    }

    func testAnIPadBetweenThePhoneAndTheBreakpointIsAPhoneToTheAppAndThePage() async throws {
        // 744 is an iPad mini held upright: a regular size class, under 768.
        for width: CGFloat in [375, 744, 767] {
            XCTAssertFalse(ShellStackModel.isWide(width: width, device: .pad), "\(width)")
            let page = try await marks(width: width, device: .pad)
            XCTAssertTrue(page.native, "\(width): the page is marked for a phone's bar")
            XCTAssertFalse(page.panes, "\(width): and keeps its own panes")
        }
        for width: CGFloat in [767.5, 768, 1024] {
            XCTAssertTrue(ShellStackModel.isWide(width: width, device: .pad), "\(width)")
        }
        for width: CGFloat in [768, 1024] {
            let page = try await marks(width: width, device: .pad)
            XCTAssertFalse(page.native, "\(width)")
            XCTAssertTrue(page.panes, "\(width): the app draws the panes")
        }
    }

    func testAnIPhoneIsNeverWideAndAMacAlwaysIs() async throws {
        // An iPhone on its side is wider than 767 and still has its bar.
        XCTAssertFalse(ShellStackModel.isWide(width: 932, device: .phone))
        let phone = try await marks(width: 932, device: .phone)
        XCTAssertTrue(phone.native)
        XCTAssertFalse(phone.panes)

        XCTAssertTrue(ShellStackModel.isWide(width: 500, device: .mac))
        let mac = try await marks(width: 500, device: .mac)
        XCTAssertFalse(mac.native)
        XCTAssertTrue(mac.panes)
    }
}
