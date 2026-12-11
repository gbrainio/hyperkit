import XCTest
import Network
import WebKit
@testable import Hyperkit

/// The files a look fetches, through a real web view from a real server: the
/// one pressed says how much of it is in as it comes, and the files beside it
/// are not waited on past their time.
@MainActor
final class PreviewFetchTests: XCTestCase {
    /// A server of two files: `/fast.png` at once, `/slow.png` a piece at a
    /// time, both with their size said up front.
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
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                    let pieces = slow ? 8 : 1
                    let size = body.count / pieces
                    func send(_ i: Int) {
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

        // The quick one comes; the slow one is stopped at the deadline.
        let start = Date()
        let rest = await ShellPreview.fetch(
            [URL(string: base + "/fast.png")!, URL(string: base + "/slow.png")!], from: web,
            into: folder, folders: [1, 2], answer: nil, within: .milliseconds(600))
        XCTAssertNotNil(rest[1])
        XCTAssertNil(rest[2])
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testTheRingStandsOnlyOnceTheFetchHasTakenAMomentAndGoesWithIt() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let ring = ShellPreviewRing.show(over: web, at: CGRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertFalse(ring.isShown)
        try await Task.sleep(for: ShellPreviewRing.delay + .milliseconds(150))
        XCTAssertTrue(ring.isShown)
        // Over the picture's middle.
        let placed = try XCTUnwrap(web.subviews.last)
        XCTAssertEqual(placed.frame.midX, 200, accuracy: 0.5)
        XCTAssertEqual(placed.frame.midY, 150, accuracy: 0.5)
        ring.fraction = 0.4
        ring.remove()
        XCTAssertFalse(ring.isShown)
        XCTAssertFalse(web.subviews.contains(placed))

        // A file in at once: no ring ever.
        let quick = ShellPreviewRing.show(over: web, at: nil)
        quick.remove()
        try await Task.sleep(for: ShellPreviewRing.delay + .milliseconds(150))
        XCTAssertFalse(quick.isShown)
    }
}
