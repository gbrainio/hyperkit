import Foundation
import Network

/// The harness's server: the fixture pages in the app's bundle, served over
/// HTTP on the loopback address at a port the system picks. It plays the
/// part of a server that speaks the protocol, so everything the app knows
/// comes from the pages, as it would from any server.
///
/// A fixture is the BODY of a page. Leading comment lines say the rest:
///
///     <!-- title: Sheet -->                   the document's <title>
///     <!-- meta shell:present: sheet -->      a <meta name content> in <head>
///     <!-- header X-Shell-Present: sheet -->  a response header
///
/// The path `/a/b` is the file `a-b.html`; `/` is `index.html`. Every page
/// gets `harness.css` and `harness.js`, which say on the page what the app
/// told it it drew.
final class FixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fixture-server")
    private let root: URL
    /// Whether `start` has answered; touched only on `queue`.
    private var answered = false

    init(root: URL) throws {
        self.root = root
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
    }

    /// Starts listening and answers with the origin once there is a port.
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.answered else { return }
                switch state {
                case .ready:
                    self.answered = true
                    let port = self.listener.port?.rawValue ?? 0
                    done.resume(returning: URL(string: "http://127.0.0.1:\(port)")!)
                case .failed(let error):
                    self.answered = true
                    done.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                self.respond(to: head, on: connection)
            } else if complete || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let line = head.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = line.split(separator: " ")
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let path = target.split(separator: "?").first.map(String.init) ?? "/"
        let (status, headers, body) = page(for: path)
        var response = "HTTP/1.1 \(status)\r\n"
        for (name, value) in headers { response += "\(name): \(value)\r\n" }
        response += "Content-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var data = Data(response.utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func page(for path: String) -> (String, [(String, String)], Data) {
        if path == "/harness.css" || path == "/harness.js",
           let data = try? Data(contentsOf: root.appendingPathComponent(String(path.dropFirst()))) {
            return ("200 OK", [("Content-Type", path.hasSuffix(".css") ? "text/css" : "text/javascript")], data)
        }
        let trimmed = path.split(separator: "/").joined(separator: "-")
        let name = trimmed.isEmpty ? "index" : trimmed
        guard let fixture = try? String(contentsOf: root.appendingPathComponent(name + ".html"), encoding: .utf8) else {
            return ("404 Not Found", [("Content-Type", "text/html; charset=utf-8")],
                    Data("<!doctype html><title>Not found</title><p>No fixture at \(path)</p>".utf8))
        }
        var title = name
        var metas = ""
        var headers: [(String, String)] = [("Content-Type", "text/html; charset=utf-8")]
        var body: [Substring] = []
        for line in fixture.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if body.isEmpty, t.hasPrefix("<!--"), t.hasSuffix("-->") {
                let inner = t.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
                if inner.hasPrefix("title:") {
                    title = inner.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if inner.hasPrefix("meta "), let colon = inner.dropFirst(5).range(of: ": ") {
                    let rest = inner.dropFirst(5)
                    metas += "<meta name=\"\(rest[..<colon.lowerBound])\" content=\"\(rest[colon.upperBound...])\">"
                } else if inner.hasPrefix("header "), let colon = inner.dropFirst(7).range(of: ": ") {
                    let rest = inner.dropFirst(7)
                    headers.append((String(rest[..<colon.lowerBound]), String(rest[colon.upperBound...])))
                }
                continue
            }
            body.append(line)
        }
        let html = """
            <!doctype html><html lang="en"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(title)</title>\(metas)
            <link rel="stylesheet" href="/harness.css"><script src="/harness.js"></script>
            </head><body data-page="\(name)">
            \(body.joined(separator: "\n"))
            </body></html>
            """
        return ("200 OK", headers, Data(html.utf8))
    }
}
