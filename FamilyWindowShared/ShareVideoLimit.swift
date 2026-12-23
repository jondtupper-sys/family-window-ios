import Foundation

/// The frame's video length limit, checked before anything uploads — a hand copy of
/// `@fw/shared`'s `packages/shared/src/video.ts` (Swift can't import it), so the Share Extension
/// stops a too-long video with exactly the web share wizard's words. Keep the numbers and wording
/// in step with that file (Jon, 2026-12-23: raised from 1 minute to 3).
enum ShareVideoLimit {
    /// `MAX_VIDEO_SECONDS` — what people are told.
    static let maxSeconds: Double = 180
    /// `MAX_VIDEO_SECONDS_ACCEPTED` — a second of slack for a clip trimmed to exactly 3:00.
    static let acceptedSeconds: Double = maxSeconds + 1

    static func isTooLong(_ durationSeconds: Double) -> Bool {
        durationSeconds.isFinite && durationSeconds > acceptedSeconds
    }

    /// "45 s", "3 min", "2 min 14 s" — rounded up, like `formatClipLength`.
    static func formatClipLength(_ durationSeconds: Double) -> String {
        let total = max(0, Int(durationSeconds.rounded(.up)))
        let minutes = total / 60
        let seconds = total % 60
        if minutes == 0 { return "\(seconds) s" }
        return seconds == 0 ? "\(minutes) min" : "\(minutes) min \(seconds) s"
    }

    /// `videoTooLongMessage` — word for word.
    static func tooLongMessage(_ durationSeconds: Double) -> String {
        "This video is \(formatClipLength(durationSeconds)) \u{2014} the frame can show videos up to 3 minutes. Trim it in Photos first (Edit \u{2192} drag the ends), then share it again."
    }

    /// Picked items with a measured duration: what may go ahead and the messages for the rest. A
    /// video whose length couldn't be read (nil) goes ahead — the server still checks it.
    static func partition<T>(_ items: [T], isVideo: (T) -> Bool, duration: (T) -> Double?) -> (accepted: [T], rejectedMessages: [String]) {
        var accepted: [T] = []
        var messages: [String] = []
        for item in items {
            if isVideo(item), let seconds = duration(item), isTooLong(seconds) {
                messages.append(tooLongMessage(seconds))
            } else {
                accepted.append(item)
            }
        }
        return (accepted, messages)
    }
}
