#if os(macOS)
import XCTest
import WebKit
@testable import Hyperkit

@MainActor
final class LocalPreviewTests: XCTestCase {
    final class Handler: NSObject, WKScriptMessageHandler {
        var request: [String: Any]?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            request = message.body as? [String: Any]
        }
    }

    func testLocalFile() async throws {
        let web = WKWebView()
        let handler = Handler()
        web.configuration.userContentController.add(handler, name: "shell")
        let origin = URL(string: "https://x.test/")!
        web.loadHTMLString("<p>Files</p>", baseURL: origin)
        while web.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await web.evaluateJavaScript(ShellLook.local + """
            window.shellPreview(new File(['local contents'], 'notes.txt', {type:'text/plain'}))
            """)
        for _ in 0..<100 where handler.request == nil { try await Task.sleep(for: .milliseconds(10)) }
        let request = try XCTUnwrap(handler.request)
        XCTAssertEqual(request["kind"] as? String, "preview")
        XCTAssertEqual(request["size"] as? Int64, 14)
        let url = try XCTUnwrap(ShellScreen.localPreview(request, origin: origin))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = await ShellPreview.Fetch.file(url, by: web, into: folder, answer: nil,
                                                 localName: request["name"] as? String)
        XCTAssertEqual(file?.lastPathComponent, "notes.txt")
        XCTAssertEqual(try file.map { try String(contentsOf: $0, encoding: .utf8) }, "local contents")
        ShellPreview.releaseBlob(url, from: web)
        let released = try await web.callAsyncJavaScript(
            "try { await fetch(url); return false } catch { return true }",
            arguments: ["url": url.absoluteString], contentWorld: .page)
        XCTAssertEqual(released as? Bool, true)
    }
}
#endif
