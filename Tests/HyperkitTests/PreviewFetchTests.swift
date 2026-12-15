import XCTest
import Network
import WebKit
@testable import Hyperkit

/// The files a look fetches, through a real web view from a real server: the
/// one pressed says how much of it is in as it comes, and the files beside it
/// are not waited on past their time.
@MainActor
final class PreviewFetchTests: XCTestCase {
    /// A server of three files: `/fast.png` at once, `/slow.png` a piece at
    /// a time, and `/stalled.png`, whose first piece comes and then nothing,
    /// all with their size said up front.
    final class Server: @unchecked Sendable {
        let listener: NWListener
        let body = Data(repeating: 7, count: 64_000)
        var port: UInt16 { listener.port?.rawValue ?? 0 }

        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [body] connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    let slow = request.hasPrefix("GET /slow")
                    let stalled = request.hasPrefix("GET /stalled")
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                    let pieces = slow || stalled ? 16 : 1
                    let size = body.count / pieces
                    func send(_ i: Int) {
                        if stalled, i > 0 { return }
                        guard i < pieces else { return connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in connection.cancel() }) }
                        let piece = body.subdata(in: i * size ..< (i == pieces - 1 ? body.count : (i + 1) * size))
                        connection.send(content: piece, completion: .contentProcessed { _ in
                            DispatchQueue.global().asyncAfter(deadline: .now() + (slow ? 0.25 : 0)) { send(i + 1) }
                        })
                    }
                    send(0)
                }
            }
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.start(queue: .global())
            _ = ready.wait(timeout: .now() + 5)
        }
    }

    func testThePressedFileSaysHowMuchIsInAndTheOthersAreNotWaitedOnPastTheirTime() async throws {
        let server = try Server()
        defer { server.listener.cancel() }
        let web = WKWebView()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fetch-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = "http://127.0.0.1:\(server.port)"

        var seen: [Double] = []
        let file = await ShellPreview.Fetch.file(
            URL(string: base + "/slow.png")!, by: web, into: folder.appendingPathComponent("0"),
            answer: nil, progress: { if let f = $0 { seen.append(f) } })
        XCTAssertNotNil(file)
        XCTAssertEqual(try file.map { try Data(contentsOf: $0).count }, 64_000)
        // Heard on its way, not only at its end.
        XCTAssertTrue(seen.contains { $0 > 0 && $0 < 1 }, "progress on the way: \(seen)")

        // The quick one is kept; the one that stalls is stopped at the
        // deadline. The deadline is the quick one coming, not a time, so a
        // loaded machine (which can take seconds over a small file) does
        // not cut the quick one off with it.
        let (fastIn, cameIn) = AsyncStream<Void>.makeStream()
        let rest = await ShellPreview.fetch(
            [URL(string: base + "/fast.png")!, URL(string: base + "/stalled.png")!], from: web,
            into: folder, folders: [1, 2], answer: nil,
            until: { for await _ in fastIn { return } },
            each: { index, _ in if index == 1 { cameIn.yield() } })
        XCTAssertNotNil(rest[1])
        XCTAssertNil(rest[2])

        // A deadline in time stops one that stalls as well.
        let late = await ShellPreview.fetch(
            [URL(string: base + "/stalled.png")!], from: web,
            into: folder, folders: [3], answer: nil, within: .milliseconds(200))
        XCTAssertTrue(late.isEmpty)
    }
}

/// How long a look waits on its file: woken by the file, or by its deadline.
@MainActor
final class PreviewWaitTests: XCTestCase {
    func testAFileThatComesWakesItsWaitBeforeTheDeadline() async {
        let arrival = ShellPreview.Arrival()
        let file = URL(fileURLWithPath: "/tmp/a.png")
        Task { @MainActor in arrival.arrive(file) }
        let start = ContinuousClock.now
        let quick = await ShellPreview.within(.seconds(60), arrival)
        XCTAssertTrue(quick)
        XCTAssertEqual(arrival.file, file)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(30))
    }

    func testAFileThatDoesNotComeIsGivenUpAtTheDeadline() async {
        let quick = await ShellPreview.within(.milliseconds(50), ShellPreview.Arrival())
        XCTAssertFalse(quick)
    }

    func testAFileAlreadyInIsNotWaitedOn() async {
        let arrival = ShellPreview.Arrival()
        arrival.arrive(nil)
        let quick = await ShellPreview.within(.seconds(60), arrival)
        XCTAssertTrue(quick)
    }
}

/// The page's half of a look (`ShellLook`), in a real web view against a
/// real server: what a tap on a picture posts, and how a link learns what
/// it stands for.
@MainActor
final class LookScriptTests: XCTestCase {
    /// Pages, pictures and files, each answering HEAD as a server would.
    final class Server: @unchecked Sendable {
        let listener: NWListener
        var port: UInt16 { listener.port?.rawValue ?? 0 }
        static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!

        init(page: String) throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    let first = request.split(separator: "\r\n").first.map(String.init) ?? ""
                    let parts = first.split(separator: " ").map(String.init)
                    let method = parts.first ?? "GET", path = parts.count > 1 ? parts[1] : "/"
                    var type = "text/html", body = Data(page.utf8), status = "200 OK", delay = 0.0
                    switch path {
                    case let p where p.hasSuffix(".png"): type = "image/png"; body = Self.png
                    case "/doc.pdf": type = "application/pdf"; body = Data("%PDF-1.4".utf8)
                    case "/nohead.pdf":
                        if method == "HEAD" { status = "405 Method Not Allowed"; body = Data() }
                        else { type = "application/pdf"; body = Data("%PDF-1.4".utf8) }
                    case "/slow": delay = 3
                    default: break
                    }
                    let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: max-age=600\r\nConnection: close\r\n\r\n"
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                        var out = Data(head.utf8)
                        if method != "HEAD" { out.append(body) }
                        connection.send(content: out, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
                    }
                }
            }
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.start(queue: .global())
            _ = ready.wait(timeout: .now() + 5)
        }
    }

    static let page = """
    <!doctype html><body>
    <img id="deco" alt="" src="/small.png">
    <img id="role" role="presentation" src="/small.png" alt="r">
    <a href="/elsewhere"><img id="inlink" alt="in a link" src="/small.png"></a>
    <button><img id="inbutton" alt="in a button" src="/small.png"></button>
    <img id="one" alt="one" src="/small.png" srcset="/small.png 1x, /big.png 2x">
    <img id="two" alt="two" src="/small.png" srcset="/w300.png 300w, /w1200.png 1200w, /w800.png 800w">
    <img id="three" alt="three" src="/three.png">
    <a id="pdf" href="/doc.pdf">a PDF</a>
    <a id="nohead" href="/nohead.pdf">a PDF whose server refuses HEAD</a>
    <a id="page" href="/next">a page</a>
    <a id="slow" href="/slow">a slow page</a>
    </body>
    """

    var web: WKWebView!
    var base = ""

    func load(_ server: Server) async throws {
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(
            source: "(function(){ var posted = window.__posted = []; function post(m) { posted.push(m); }\n" + ShellLook.script + "\n})();",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 2000), configuration: configuration)
        base = "http://127.0.0.1:\(server.port)"
        web.load(URLRequest(url: URL(string: base + "/")!))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && !!window.__posted && Array.prototype.every.call(document.images, function(i){ return i.complete })")) as? Bool == true { return }
        }
        XCTFail("the page did not load")
    }

    func js(_ source: String) async throws -> Any? { try await web.evaluateJavaScript(source) }

    func posted(after ms: Int = 600) async throws -> [[String: Any]] {
        try await Task.sleep(for: .milliseconds(ms))
        return (try await js("window.__posted") as? [[String: Any]]) ?? []
    }

    func testATappedPictureOpensWithItsBytesAndTheRowOfThePagesPictures() async throws {
        let server = try Server(page: Self.page)
        defer { server.listener.cancel() }
        try await load(server)

        // Decorative, in a link, in a button: not pictures to look at.
        for id in ["deco", "role", "inbutton"] {
            _ = try await js("document.getElementById('\(id)').click()")
        }
        let none = try await posted()
        XCTAssertTrue(none.isEmpty, "\(none)")

        _ = try await js("document.getElementById('two').click()")
        let all = try await posted()
        let look = try XCTUnwrap(all.first)
        XCTAssertEqual(look["kind"] as? String, "preview")
        XCTAssertEqual(look["picture"] as? Bool, true)
        // The row: every picture to look at, in order, each its largest.
        XCTAssertEqual(look["files"] as? [String], [base + "/big.png", base + "/w1200.png", base + "/three.png"])
        XCTAssertEqual(look["at"] as? Int, 1)
        XCTAssertEqual((look["frames"] as? [[Double]])?.count, 3)
        // What it shows already: its own bytes, from the cache.
        // (the candidate the page chose for its width)
        XCTAssertEqual(look["shown"] as? String, base + "/w800.png")
        XCTAssertEqual((look["bytes"] as? String).flatMap { Data(base64Encoded: $0) }, Server.png)
        XCTAssertEqual(look["type"] as? String, "image/png")
    }

    func testALinkLearnsWhatItStandsForAndOnlyAFileOpens() async throws {
        let server = try Server(page: Self.page)
        defer { server.listener.cancel() }
        try await load(server)

        // A PDF: known as the finger comes down, opened on the lift.
        _ = try await js("var a = document.getElementById('pdf'); a.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); a.click()")
        var looks = try await posted()
        XCTAssertEqual(looks.count, 1)
        XCTAssertEqual(looks.first?["files"] as? [String], [base + "/doc.pdf"])
        XCTAssertEqual(looks.first?["picture"] as? Bool, false)

        // A server that refuses HEAD: the first byte of a GET says it.
        _ = try await js("window.__posted.length = 0; document.getElementById('nohead').click()")
        looks = try await posted()
        XCTAssertEqual(looks.first?["files"] as? [String], [base + "/nohead.pdf"])

        // A page goes on as a link.
        _ = try await js("window.__posted.length = 0; document.getElementById('page').click()")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(web.url?.path, "/next")
    }

    func testALinkWhoseTypeIsSlowIsNotHeldPastItsTime() async throws {
        let server = try Server(page: Self.page)
        defer { server.listener.cancel() }
        try await load(server)
        let start = Date()
        _ = try await js("document.getElementById('slow').click()")
        // The HEAD takes 3 s; the link goes on at 0.3 s, and its page (as
        // slow) is under way long before the HEAD answers.
        for _ in 0..<40 where web.url?.path != "/slow" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(web.url?.path, "/slow")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }
}
