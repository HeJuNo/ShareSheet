import AVFoundation
import Foundation

/// Joins YouTube's separate DASH video and audio streams into one playable mp4.
public enum YouTubeMuxer {
    struct MuxError: Error, CustomStringConvertible {
        var description: String
    }

    /// `duration` trims the streams: YouTube's DASH video ends with an empty sample at twice the movie
    /// length, whose bogus duration would otherwise double the output's runtime.
    public static func remux(video: URL, audio: URL?, duration: TimeInterval, to output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw MuxError(description: "the video stream has no video track")
        }
        // Without a player duration the source's own (possibly doubled) length is all there is.
        let seconds = duration > 0 ? duration : try await videoAsset.load(.duration).seconds
        let composition = AVMutableComposition()
        guard let composedVideo = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MuxError(description: "the composition takes no video track") }
        let videoRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        try composedVideo.insertTimeRange(videoRange, of: videoTrack, at: .zero)

        if let audio {
            let audioAsset = AVURLAsset(url: audio)
            if let audioTrack = try? await audioAsset.loadTracks(withMediaType: .audio).first,
               let composedAudio = composition.addMutableTrack(
                   withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                // The audio may end a frame or two after the video.
                let audioRange = CMTimeRange(
                    start: .zero,
                    duration: CMTimeMinimum(videoRange.duration, try await audioTrack.load(.timeRange).duration))
                try? composedAudio.insertTimeRange(audioRange, of: audioTrack, at: .zero)
            }
        }

        guard let export = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw MuxError(description: "no export session") }
        try await export.export(to: output, as: .mp4)
    }
}
