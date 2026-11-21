import Foundation
import WebKit

/// Same origin is scheme, host and port: the web's definition, and the only
/// one the shell uses. Comparing hosts alone let `http://` or another port
/// of our host count as ours (adversarial review, 2026-10-06).
extension URL {
    public func isSameOrigin(as other: URL) -> Bool {
        guard let scheme = scheme?.lowercased(), scheme == other.scheme?.lowercased(),
              let host = host()?.lowercased(), host == other.host()?.lowercased()
        else { return false }
        return Self.effectivePort(port, scheme) == Self.effectivePort(other.port, scheme)
    }

    static func effectivePort(_ port: Int?, _ scheme: String) -> Int? {
        if let port, port != 0 { return port }
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}

extension WKSecurityOrigin {
    /// Whether this frame's origin is `url`'s origin. WebKit reports the
    /// default port as 0.
    func matches(_ url: URL) -> Bool {
        let scheme = self.protocol.lowercased()
        guard scheme == url.scheme?.lowercased(), host.lowercased() == url.host()?.lowercased()
        else { return false }
        return URL.effectivePort(port, scheme) == URL.effectivePort(url.port, scheme)
    }
}
