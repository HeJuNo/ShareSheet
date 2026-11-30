import Foundation
import SharesheetCore

/// Downloads a YouTube video: the player's best H.264 stream up to 720p plus its audio, joined into one mp4.
/// YouTube serves no progressive format any more, so the two DASH streams are muxed locally.
public struct YouTubeMediaLoader: Sendable {
    public typealias Diagnostics = @Sendable (String) async -> Void
    public typealias Download = MediaDownload
    public typealias Muxing = @Sendable (_ video: URL, _ audio: URL?, _ duration: TimeInterval, _ output: URL) async throws -> Void

    public struct Limits: Sendable {
        public var maxHeight: Int
        public var maxFileBytes: Int
        public var totalBytes: Int
        public var fileTimeout: TimeInterval

        public init(
            maxHeight: Int = 720, maxFileBytes: Int = 100_000_000,
            totalBytes: Int = 150_000_000, fileTimeout: TimeInterval = 60
        ) {
            self.maxHeight = maxHeight
            self.maxFileBytes = maxFileBytes
            self.totalBytes = totalBytes
            self.fileTimeout = fileTimeout
        }
    }

    /// Ranged requests: googlevideo throttles a plain full download of these URLs to a trickle.
    /// shortcut: YouTube may stop serving ranges, upgrade to solving its n challenge then.
    private static let chunkBytes = 2_000_000

    private let limits: Limits
    private let urlSession: URLSession
    private let diagnostics: Diagnostics?
    private let mux: Muxing

    public init(limits: Limits = Limits(), diagnostics: Diagnostics? = nil) {
        self.init(limits: limits, configuration: .ephemeral, diagnostics: diagnostics, mux: YouTubeMuxer.remux)
    }

    init(
        limits: Limits, configuration: URLSessionConfiguration, diagnostics: Diagnostics?,
        mux: @escaping Muxing
    ) {
        configuration.timeoutIntervalForRequest = limits.fileTimeout
        configuration.timeoutIntervalForResource = max(limits.fileTimeout, 300)
        self.limits = limits
        self.urlSession = URLSession(configuration: configuration)
        self.diagnostics = diagnostics
        self.mux = mux
    }

    /// The caller owns the temporary folder in `files` and removes it after copying.
    public func download(for videoURL: URL) async -> Download? {
        guard let id = YouTubeVideoID.string(from: videoURL) else { return nil }

        let html: String
        do {
            let (data, _) = try await urlSession.data(for: YouTubePlayer.embedRequest(videoID: id))
            html = String(decoding: data, as: UTF8.self)
        } catch {
            await report(videoURL: videoURL, stage: "embed page", detail: Self.describe(error))
            return nil
        }
        guard let visitorData = YouTubePlayer.visitorData(fromHTML: html) else {
            await report(videoURL: videoURL, stage: "embed page", detail: "the page carries no visitor id")
            return nil
        }

        let player: YouTubePlayer.Response
        do {
            let (data, _) = try await urlSession.data(
                for: YouTubePlayer.playerRequest(videoID: id, visitorData: visitorData))
            player = try YouTubePlayer.decode(data)
        } catch {
            await report(videoURL: videoURL, stage: "player", detail: Self.describe(error))
            return nil
        }
        guard player.playabilityStatus.status == "OK" else {
            let reason = player.playabilityStatus.reason ?? player.playabilityStatus.status
            await report(videoURL: videoURL, stage: "player", detail: reason)
            return nil
        }

        let fallbackDuration = player.videoDetails?.lengthSeconds.flatMap(Double.init) ?? 0
        guard let title = player.videoDetails?.title,
              let selection = YouTubePlayer.selection(
                  from: player.streamingData?.adaptiveFormats ?? [], maxHeight: limits.maxHeight,
                  maxFileBytes: limits.maxFileBytes, totalBytes: limits.totalBytes,
                  fallbackDuration: fallbackDuration)
        else {
            await report(
                videoURL: videoURL, stage: "formats",
                detail: "no H.264 stream within \(limits.maxHeight)p and \(limits.maxFileBytes) bytes")
            return nil
        }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "youtube-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
        else {
            await report(videoURL: videoURL, stage: "create temporary folder", detail: directory.path)
            return nil
        }

        let videoFile: URL
        do {
            videoFile = try await download(selection.video, named: "video.mp4", to: directory)
        } catch {
            await report(videoURL: videoURL, stage: "download video", detail: Self.describe(error))
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        var audioFile: URL?
        if let audio = selection.audio {
            do {
                audioFile = try await download(audio, named: "audio.m4a", to: directory)
            } catch {
                // A silent video beats none, so the mux goes ahead without the audio.
                await report(videoURL: videoURL, stage: "download audio", detail: Self.describe(error))
            }
        }

        let output = directory.appending(path: "play.mp4")
        do {
            try await mux(videoFile, audioFile, selection.duration, output)
        } catch {
            await report(videoURL: videoURL, stage: "mux", detail: Self.describe(error))
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: output.path))?[.size] as? NSNumber
        guard let bytes = size?.intValue, bytes > 0, bytes <= limits.totalBytes else {
            await report(videoURL: videoURL, stage: "mux", detail: "the mp4 is missing or over the size limit")
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        return MediaDownload(files: [output], caption: title)
    }

    private func download(
        _ format: YouTubePlayer.Format, named name: String, to directory: URL
    ) async throws -> URL {
        guard let url = format.url else { throw YouTubeDownloadError.missingURL }
        let target = directory.appending(path: name)
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }

        var offset = 0
        let expected = format.bytes
        while true {
            var request = URLRequest(url: url)
            request.timeoutInterval = limits.fileTimeout
            let end = min(offset + Self.chunkBytes - 1, (expected ?? .max) - 1)
            request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw YouTubeDownloadError.badResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw YouTubeDownloadError.status(http.statusCode)
            }
            try handle.write(contentsOf: data)
            offset += data.count
            // A 200 means the server ignored the range and sent the whole file.
            if http.statusCode == 200 || data.isEmpty { break }
            if let expected, offset >= expected { break }
            if data.count < Self.chunkBytes { break }
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.size] as? NSNumber
        let bytes = size?.intValue ?? 0
        guard bytes > 0, bytes <= limits.maxFileBytes else { throw YouTubeDownloadError.empty }
        return target
    }

    private enum YouTubeDownloadError: Error, CustomStringConvertible {
        case missingURL
        case badResponse
        case status(Int)
        case empty

        var description: String {
            switch self {
            case .missingURL: "the format has no stream URL"
            case .badResponse: "no HTTP response"
            case .status(let code): "HTTP \(code)"
            case .empty: "the download is empty or over the size limit"
            }
        }
    }

    private func report(videoURL: URL, stage: String, detail: String) async {
        guard let diagnostics else { return }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let report = [
            "# Bug: YouTube media download failed",
            "",
            "- When: \(ISO8601DateFormatter().string(from: Date()))",
            "- Video: \(videoURL.absoluteString)",
            "- Stage: \(stage)",
            "- Detail: \(detail)",
            "- App: \(version) (\(build)), iOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
        ].joined(separator: "\n") + "\n"
        await diagnostics(report)
    }

    private static func describe(_ error: any Error) -> String {
        if let error = error as? URLError { return "\(error.code.rawValue) \(error.localizedDescription)" }
        if let error = error as? YouTubeDownloadError { return error.description }
        return String(describing: error)
    }
}
