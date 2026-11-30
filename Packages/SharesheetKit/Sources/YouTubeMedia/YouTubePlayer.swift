import Foundation

/// What this app needs from YouTube's web player: the visitor id from the embed page, the innerTube player
/// request, and the stream formats it answers with.
enum YouTubePlayer {
    struct Format: Decodable, Equatable, Sendable {
        var itag: Int
        var url: URL?
        var mimeType: String
        /// A string in the response, e.g. "18294110"; nil for playlists.
        var contentLength: String?
        var height: Int?
        var qualityLabel: String?
        var approxDurationMs: String?

        var bytes: Int? { contentLength.flatMap(Int.init) }
    }

    struct VideoDetails: Decodable, Equatable, Sendable {
        var title: String
        var lengthSeconds: String?
    }

    struct Response: Decodable, Equatable, Sendable {
        struct PlayabilityStatus: Decodable, Equatable, Sendable {
            var status: String
            var reason: String?
        }

        struct StreamingData: Decodable, Equatable, Sendable {
            var adaptiveFormats: [Format]?
        }

        var playabilityStatus: PlayabilityStatus
        var videoDetails: VideoDetails?
        var streamingData: StreamingData?
    }

    struct Selection: Equatable, Sendable {
        var video: Format
        var audio: Format?
        var duration: TimeInterval
    }

    /// A desktop Safari string: the visionOS client the player request imitates offers direct stream URLs.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    static func embedRequest(videoID: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/embed/\(videoID)")!)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                         forHTTPHeaderField: "Accept")
        request.setValue("en-us,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// The page carries the visitor id the player request must echo; without it YouTube answers LOGIN_REQUIRED.
    static func visitorData(fromHTML html: String) -> String? {
        guard let marker = html.range(of: #""visitorData":""#),
              let end = html.range(of: "\"", range: marker.upperBound..<html.endIndex)
        else { return nil }
        let value = String(html[marker.upperBound..<end.lowerBound])
        return value.isEmpty ? nil : value
    }

    static func playerRequest(videoID: String, visitorData: String) -> URLRequest {
        var request = URLRequest(
            url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("101", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("1.02", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body(videoID: videoID))
        return request
    }

    private static func body(videoID: String) -> [String: Any] {
        [
            "context": [
                "client": [
                    "clientName": "VISIONOS", "clientVersion": "1.02",
                    "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
                    "userAgent": userAgent, "osName": "visionOS", "osVersion": "26.5.23O471",
                    "hl": "en", "timeZone": "UTC", "utcOffsetMinutes": 0,
                ]
            ],
            "videoId": videoID,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
    }

    static func decode(_ data: Data) throws -> Response {
        try JSONDecoder().decode(Response.self, from: data)
    }

    /// The best H.264 video within the limits, with the stereo audio that goes with it.
    static func selection(
        from formats: [Format], maxHeight: Int, maxFileBytes: Int, totalBytes: Int,
        fallbackDuration: TimeInterval
    ) -> Selection? {
        func fits(_ format: Format) -> Bool { (format.bytes ?? 0) <= maxFileBytes }

        let videos = formats.filter {
            $0.url != nil && $0.mimeType.hasPrefix("video/mp4") && $0.mimeType.contains("avc1")
                && ($0.height ?? 0) > 0 && ($0.height ?? 0) <= maxHeight && fits($0)
        }
        guard let video = videos.max(by: { lhs, rhs in
            if lhs.height != rhs.height { return (lhs.height ?? 0) < (rhs.height ?? 0) }
            return (lhs.bytes ?? 0) < (rhs.bytes ?? 0)
        }) else { return nil }

        let audioCandidates = formats.filter {
            $0.url != nil && $0.mimeType.hasPrefix("audio/mp4") && fits($0)
        }
        let audio = audioCandidates.first { $0.itag == 140 } ?? audioCandidates.first { $0.itag == 139 }
            ?? audioCandidates.first
        guard (video.bytes ?? 0) + (audio?.bytes ?? 0) <= totalBytes else { return nil }

        let duration = video.approxDurationMs.flatMap(Double.init).map { $0 / 1000 } ?? fallbackDuration
        return Selection(video: video, audio: audio, duration: duration)
    }
}
