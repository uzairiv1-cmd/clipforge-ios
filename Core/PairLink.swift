import Foundation

/// What the iPhone needs to talk to ClipForge on a PC: its address on the Wi-Fi and the pairing code.
public struct PairLink: Equatable, Sendable {
    public var host: String      // "192.168.1.20:8000"
    public var token: String
    public var name: String

    public init(host: String, token: String, name: String = "PC") {
        self.host = host
        self.token = token
        self.name = name
    }

    /// From the desktop's QR code: clipforge://pair?host=192.168.1.20:8000&token=...&name=...
    public static func parse(_ url: URL) -> PairLink? {
        guard url.scheme?.lowercased() == "clipforge", url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespaces) }
        guard let host = value("host").flatMap(normalizeHost), let token = value("token"), !token.isEmpty else { return nil }
        let name = value("name").flatMap { $0.isEmpty ? nil : $0 } ?? "PC"
        return PairLink(host: host, token: token, name: name)
    }

    /// What someone typed: "192.168.1.20", "192.168.1.20:8000" or "http://192.168.1.20:8000/".
    public static func normalizeHost(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["http://", "https://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, !text.contains("/"), !text.contains(" ") else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, !parts[0].isEmpty else { return nil }
        if parts.count == 2 {
            guard let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
            return "\(parts[0]):\(port)"
        }
        return "\(text):8000"
    }

    public var baseURL: URL { URL(string: "http://\(host)")! }
}
