import Foundation
import Testing
import SharesheetCore
@testable import YouTubeMedia

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var _requests: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { _requests } }

    static func serve(_ url: String, _ reply: Reply) {
        lock.withLock { replies[url] = reply }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self._requests.append(request) }
        guard let url = request.url, let reply = Self.lock.withLock({ Self.replies[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var status = reply.status
        var body = reply.body
        var headers = reply.headers
        if let range = request.value(forHTTPHeaderField: "Range"),
           let bounds = Self.bounds(range), bounds.lowerBound < reply.body.count {
            let upper = min(bounds.upperBound, reply.body.count - 1)
            body = reply.body.subdata(in: bounds.lowerBound..<(upper + 1))
            status = 206
            headers["Content-Range"] = "bytes \(bounds.lowerBound)-\(upper)/\(reply.body.count)"
        }
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func bounds(_ header: String) -> ClosedRange<Int>? {
        guard header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-")
        guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]) else { return nil }
        return start...max(start, end)
    }

    override func stopLoading() {}
}

private final class ReportSink: @unchecked Sendable {
    private let lock = NSLock()
    private var _reports: [String] = []

    var reports: [String] { lock.withLock { _reports } }
    func record(_ report: String) { lock.withLock { _reports.append(report) } }
}

private final class MuxRecorder: @unchecked Sendable {
    struct Call: Sendable {
        var video: URL
        var audio: URL?
        var duration: TimeInterval
        var output: URL
    }

    private let lock = NSLock()
    private var _calls: [Call] = []

    var calls: [Call] { lock.withLock { _calls } }
    func record(_ call: Call) { lock.withLock { _calls.append(call) } }
}

private func loader(
    limits: YouTubeMediaLoader.Limits = .init(),
    diagnostics: YouTubeMediaLoader.Diagnostics? = nil,
    recorder: MuxRecorder
) -> YouTubeMediaLoader {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return YouTubeMediaLoader(
        limits: limits, configuration: configuration, diagnostics: diagnostics,
        mux: { video, audio, duration, output in
            try Data("muxed".utf8).write(to: output)
            recorder.record(.init(video: video, audio: audio, duration: duration, output: output))
        })
}

private let videoID = "aqz-KE-bpKQ"
private let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)")!
private let embedURL = "https://www.youtube.com/embed/\(videoID)"
private let playerURL = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"

private func playerJSON(status: String = "OK", video: String, audio: String, videoBytes: String = "6") -> String {
    #"""
    {"playabilityStatus":{"status":"\#(status)"},
     "videoDetails":{"title":"A video","lengthSeconds":"634"},
     "streamingData":{"adaptiveFormats":[
      {"itag":140,"url":"\#(audio)","mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","contentLength":"4"},
      {"itag":136,"url":"\#(video)","mimeType":"video/mp4; codecs=\"avc1.4D401F\"","height":720,"contentLength":"\#(videoBytes)","approxDurationMs":"634624"}]}}
    """#
}

@Suite(.serialized)
struct YouTubeMediaLoaderTests {
    private func serveEmbed() {
        StubProtocol.serve(embedURL, .init(body: Data(#"{"visitorData":"VISITOR"}"#.utf8)))
    }

    @Test func downloadsVideoAndAudioAndMuxesThem() async throws {
        let video = "https://\(UUID().uuidString).test/video"
        let audio = "https://\(UUID().uuidString).test/audio"
        serveEmbed()
        StubProtocol.serve(playerURL, .init(body: Data(playerJSON(video: video, audio: audio).utf8)))
        StubProtocol.serve(video, .init(body: Data("video!".utf8)))
        StubProtocol.serve(audio, .init(body: Data("audio".utf8)))
        let recorder = MuxRecorder()

        let download = try #require(
            await loader(recorder: recorder).download(for: watchURL))
        defer { try? FileManager.default.removeItem(at: download.files[0].deletingLastPathComponent()) }

        #expect(download.files.map(\.pathExtension) == ["mp4"])
        #expect(try String(contentsOf: download.files[0], encoding: .utf8) == "muxed")
        #expect(download.caption == "A video")
        let call = try #require(recorder.calls.first)
        #expect(call.video.lastPathComponent == "video.mp4")
        #expect(call.audio?.lastPathComponent == "audio.m4a")
        #expect(call.duration == 634.624)

        let playerRequest = try #require(StubProtocol.requests.first { $0.url?.absoluteString == playerURL })
        #expect(playerRequest.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == "VISITOR")
        #expect(playerRequest.httpMethod == "POST")
        let videoRequest = try #require(StubProtocol.requests.first { $0.url?.absoluteString == video })
        #expect(videoRequest.value(forHTTPHeaderField: "Range") != nil)
    }

    @Test func unusableVideoIsReported() async {
        serveEmbed()
        StubProtocol.serve(
            playerURL,
            .init(body: Data(playerJSON(
                status: "LOGIN_REQUIRED", video: "https://x.test/v", audio: "https://x.test/a").utf8)))
        let sink = ReportSink()

        #expect(await loader(diagnostics: { sink.record($0) }, recorder: MuxRecorder())
            .download(for: watchURL) == nil)

        let report = sink.reports.first
        #expect(report?.contains("# Bug: YouTube media download failed") == true)
        #expect(report?.contains("LOGIN_REQUIRED") == true)
    }

    @Test func anEmbedPageWithoutVisitorIdIsReported() async {
        StubProtocol.serve(embedURL, .init(body: Data("<html></html>".utf8)))
        let sink = ReportSink()

        #expect(await loader(diagnostics: { sink.record($0) }, recorder: MuxRecorder())
            .download(for: watchURL) == nil)
        #expect(sink.reports.first?.contains("visitor id") == true)
    }

    @Test func aFailedAudioDownloadStillReturnsTheVideo() async throws {
        let video = "https://\(UUID().uuidString).test/video"
        let audio = "https://\(UUID().uuidString).test/audio"
        serveEmbed()
        StubProtocol.serve(playerURL, .init(body: Data(playerJSON(video: video, audio: audio).utf8)))
        StubProtocol.serve(video, .init(body: Data("video!".utf8)))
        // No reply for the audio URL: the stub fails that request.
        let recorder = MuxRecorder()

        let download = try #require(
            await loader(recorder: recorder).download(for: watchURL))
        defer { try? FileManager.default.removeItem(at: download.files[0].deletingLastPathComponent()) }

        #expect(download.files.count == 1)
        #expect(recorder.calls.first?.audio == nil)
    }

    @Test func noStreamWithinTheLimitsIsReported() async {
        serveEmbed()
        StubProtocol.serve(
            playerURL,
            .init(body: Data(playerJSON(
                video: "https://x.test/v", audio: "https://x.test/a", videoBytes: "999999999").utf8)))
        let sink = ReportSink()

        var limits = YouTubeMediaLoader.Limits()
        limits.maxFileBytes = 1000
        #expect(await loader(limits: limits, diagnostics: { sink.record($0) }, recorder: MuxRecorder())
            .download(for: watchURL) == nil)
        #expect(sink.reports.first?.contains("no H.264 stream") == true)
    }
}
