import Foundation

/// Turns what the user pasted into a URL that downloads the video file itself.
public enum LinkRules {
    public enum Problem: Error, Equatable, LocalizedError {
        case notALink
        case streamingSite(String)

        public var errorDescription: String? {
            switch self {
            case .notALink:
                return "That doesn't look like a web link."
            case .streamingSite(let site):
                return "\(site) videos can't be downloaded inside an iPhone app. Save the video to your iPhone first, "
                    + "or paste a direct link to a video file (Dropbox, Google Drive, or a link ending in .mp4 or .mov). "
                    + "The PC version of ClipForge accepts \(site) links."
            }
        }
    }

    static let streamingSites: [(String, String)] = [
        ("youtube.com", "YouTube"), ("youtu.be", "YouTube"), ("tiktok.com", "TikTok"),
        ("instagram.com", "Instagram"), ("facebook.com", "Facebook"), ("fb.watch", "Facebook"),
        ("twitter.com", "X"), ("x.com", "X"), ("twitch.tv", "Twitch"), ("vimeo.com", "Vimeo"),
    ]

    public static func downloadURL(for pasted: String) throws -> URL {
        var text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            text = "https://" + text
        }
        guard var comps = URLComponents(string: text), let host = comps.host?.lowercased(), host.contains(".") else {
            throw Problem.notALink
        }
        for (domain, name) in streamingSites where host == domain || host.hasSuffix("." + domain) {
            throw Problem.streamingSite(name)
        }

        // Dropbox share links show a web page unless asked for the raw file.
        if host.hasSuffix("dropbox.com") {
            var items = (comps.queryItems ?? []).filter { $0.name != "dl" && $0.name != "raw" }
            items.append(URLQueryItem(name: "dl", value: "1"))
            comps.queryItems = items
            return comps.url!
        }

        // Google Drive: /file/d/<id>/view or ?id=<id>  ->  direct download (confirm=t skips the virus-scan page).
        if host == "drive.google.com" || host == "docs.google.com" || host == "drive.usercontent.google.com" {
            var id: String?
            let parts = comps.path.split(separator: "/").map(String.init)
            if let i = parts.firstIndex(of: "d"), i + 1 < parts.count { id = parts[i + 1] }
            if id == nil { id = comps.queryItems?.first(where: { $0.name == "id" })?.value }
            if let id {
                var direct = URLComponents(string: "https://drive.usercontent.google.com/download")!
                direct.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "export", value: "download"),
                                     URLQueryItem(name: "confirm", value: "t")]
                return direct.url!
            }
        }
        guard let url = comps.url else { throw Problem.notALink }
        return url
    }
}
