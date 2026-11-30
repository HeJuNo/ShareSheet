import Foundation

/// The 11-character id of a youtube.com or youtu.be video link.
public enum YouTubeVideoID {
    public static func string(from url: URL) -> String? {
        guard url.isWebPage, let host = url.host()?.lowercased() else { return nil }
        let parts = url.path().split(separator: "/").map(String.init)
        let id: String?
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            id = parts.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if parts.first == "watch" {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "v" }?.value
            } else if ["shorts", "live", "embed", "v"].contains(parts.first ?? ""), parts.count > 1 {
                id = parts[1]
            } else {
                id = nil
            }
        } else {
            id = nil
        }
        guard let id, id.count == 11,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return id
    }
}
