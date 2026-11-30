import Foundation
import Testing
@testable import YouTubeMedia

struct YouTubeVideoIDTests {
    @Test(arguments: [
        ("https://www.youtube.com/watch?v=aqz-KE-bpKQ", "aqz-KE-bpKQ"),
        ("https://youtube.com/watch?v=aqz-KE-bpKQ&t=10", "aqz-KE-bpKQ"),
        ("https://m.youtube.com/watch?v=aqz-KE-bpKQ", "aqz-KE-bpKQ"),
        ("https://music.youtube.com/watch?v=aqz-KE-bpKQ", "aqz-KE-bpKQ"),
        ("https://youtu.be/aqz-KE-bpKQ?si=abc", "aqz-KE-bpKQ"),
        ("https://www.youtube.com/shorts/aqz-KE-bpKQ", "aqz-KE-bpKQ"),
        ("https://www.youtube.com/live/aqz-KE-bpKQ", "aqz-KE-bpKQ"),
        ("https://www.youtube.com/embed/aqz-KE-bpKQ", "aqz-KE-bpKQ"),
    ])
    func readsTheID(link: String, id: String) {
        #expect(YouTubeVideoID.string(from: URL(string: link)!) == id)
    }

    @Test(arguments: [
        "https://www.youtube.com/",
        "https://www.youtube.com/@channel",
        "https://www.youtube.com/playlist?list=PL123",
        "https://www.youtube.com/watch?v=short",
        "https://www.youtube.com/watch?v=aqz-KE-bpKQextra",
        "https://example.com/watch?v=aqz-KE-bpKQ",
        "https://vimeo.com/12345",
    ])
    func ignoresOthers(link: String) {
        #expect(YouTubeVideoID.string(from: URL(string: link)!) == nil)
    }
}
