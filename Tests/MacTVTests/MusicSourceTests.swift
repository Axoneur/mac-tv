import Foundation
import Testing
@testable import MacTV

struct MusicSourceTests {
    @Test
    func loadsOnlyOneHTTPOrHTTPSURL() throws {
        let https = try file("https://music.example.org/listen\n")
        let http = try file("http://audio.example.net/stream")
        let fileURL = try file("file:///tmp/music")
        let noHost = try file("https://")
        let multiple = try file("https://one.example\nhttps://two.example")
        defer {
            for url in [https, http, fileURL, noHost, multiple] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        #expect(MusicSource.load(from: https)?.absoluteString
                == "https://music.example.org/listen")
        #expect(MusicSource.load(from: http)?.scheme == "http")
        #expect(MusicSource.load(from: fileURL) == nil)
        #expect(MusicSource.load(from: noHost) == nil)
        #expect(MusicSource.load(from: multiple) == nil)
    }

    @Test
    func missingFileIsIgnored() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("music-source-\(UUID().uuidString).txt")
        #expect(MusicSource.load(from: missing) == nil)
    }

    private func file(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("music-source-\(UUID().uuidString).txt")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
