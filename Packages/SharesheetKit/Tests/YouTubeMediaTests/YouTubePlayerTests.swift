import Foundation
import Testing
@testable import YouTubeMedia

struct YouTubePlayerTests {
    @Test func readsTheVisitorIdFromTheEmbedPage() {
        let html = #"...{"VISITOR_DATA":{"visitorData":"CgtBYW0zR0dTeWdsTSjp6rXYBjIs"},"x":1}..."#
        #expect(YouTubePlayer.visitorData(fromHTML: html) == "CgtBYW0zR0dTeWdsTSjp6rXYBjIs")
        #expect(YouTubePlayer.visitorData(fromHTML: "<html></html>") == nil)
        #expect(YouTubePlayer.visitorData(fromHTML: #""visitorData":"""#) == nil)
    }

    private func format(
        _ itag: Int, _ mime: String, height: Int? = nil, bytes: String? = nil, url: Bool = true
    ) -> YouTubePlayer.Format {
        YouTubePlayer.Format(
            itag: itag, url: url ? URL(string: "https://media.test/\(itag)") : nil, mimeType: mime,
            contentLength: bytes, height: height, qualityLabel: height.map { "\($0)p" },
            approxDurationMs: "634624")
    }

    @Test func picksTheBestAvcVideoAndStereoAudio() throws {
        let formats = [
            format(140, #"audio/mp4; codecs="mp4a.40.2""#, bytes: "100"),
            format(251, #"audio/webm; codecs="opus""#, bytes: "50"),
            format(401, #"video/mp4; codecs="av01.0.12""#, height: 2160, bytes: "900"),
            format(137, #"video/mp4; codecs="avc1.6400""#, height: 1080, bytes: "500"),
            format(136, #"video/mp4; codecs="avc1.4D40""#, height: 720, bytes: "300"),
            format(134, #"video/mp4; codecs="avc1.4D40""#, height: 360, bytes: "100"),
            format(135, #"video/mp4; codecs="avc1.4D40""#, height: 480, bytes: "200", url: false),
        ]
        let selection = try #require(
            YouTubePlayer.selection(
                from: formats, maxHeight: 720, maxFileBytes: 1000, totalBytes: 2000,
                fallbackDuration: 600))
        #expect(selection.video.itag == 136)
        #expect(selection.audio?.itag == 140)
        #expect(selection.duration == 634.624)
    }

    @Test func fallsBackToSmallerVideoWhenTheBestDoesNotFit() throws {
        let formats = [
            format(136, #"video/mp4; codecs="avc1.4D40""#, height: 720, bytes: "2000"),
            format(134, #"video/mp4; codecs="avc1.4D40""#, height: 360, bytes: "500"),
        ]
        let selection = try #require(
            YouTubePlayer.selection(
                from: formats, maxHeight: 720, maxFileBytes: 1000, totalBytes: 2000,
                fallbackDuration: 60))
        #expect(selection.video.itag == 134)
        #expect(selection.audio == nil)
        #expect(selection.duration == 634.624)
    }

    @Test func noVideoWithinTheLimits() {
        let formats = [
            format(136, #"video/mp4; codecs="avc1.4D40""#, height: 720, bytes: "2000"),
            format(137, #"video/mp4; codecs="avc1.6400""#, height: 1080, bytes: "100"),
        ]
        #expect(YouTubePlayer.selection(
            from: formats, maxHeight: 720, maxFileBytes: 1000, totalBytes: 2000, fallbackDuration: 60) == nil)
    }

    @Test func durationFallsBackToTheVideoDetails() throws {
        let formats = [YouTubePlayer.Format(
            itag: 134, url: URL(string: "https://media.test/134"),
            mimeType: #"video/mp4; codecs="avc1.4D40""#, contentLength: "500", height: 360,
            qualityLabel: "360p", approxDurationMs: nil)]
        let selection = try #require(
            YouTubePlayer.selection(
                from: formats, maxHeight: 720, maxFileBytes: 1000, totalBytes: 2000,
                fallbackDuration: 600))
        #expect(selection.duration == 600)
    }

    @Test func decodesAPlayerResponse() throws {
        let json = #"""
            {"playabilityStatus":{"status":"OK"},
             "videoDetails":{"title":"A video","lengthSeconds":"634"},
             "streamingData":{"adaptiveFormats":[
              {"itag":134,"url":"https://media.test/v","mimeType":"video/mp4; codecs=\"avc1.4D401E\"","height":360,"contentLength":"18","approxDurationMs":"634624"}]}}
            """#
        let response = try YouTubePlayer.decode(Data(json.utf8))
        #expect(response.playabilityStatus.status == "OK")
        #expect(response.videoDetails?.title == "A video")
        #expect(response.streamingData?.adaptiveFormats?.first?.bytes == 18)
        #expect(response.streamingData?.adaptiveFormats?.first?.url == URL(string: "https://media.test/v"))
    }
}
