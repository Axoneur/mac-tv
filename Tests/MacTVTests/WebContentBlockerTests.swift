import Foundation
import Testing
@testable import MacTV

@Suite @MainActor
struct WebContentBlockerTests {
    @Test
    func rulesAreValidAndOnlyBlockKnownThirdPartyAdHosts() throws {
        let data = try #require(WebContentBlocker.rules.data(using: .utf8))
        let rules = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let first = try #require(rules.first)
        let trigger = try #require(first["trigger"] as? [String: Any])
        let domains = try #require(trigger["if-domain"] as? [String])
        #expect(trigger["load-type"] as? [String] == ["third-party"])
        #expect(domains.contains("*doubleclick.net"))
        #expect(domains.contains("*googlesyndication.com"))
        #expect(first["action"] as? [String: String] == ["type": "block"])
    }

    @Test
    func youtubeAdSkipOnlyTargetsSkippableAdControls() {
        #expect(YouTubeAdSkip.script.contains(".ytp-ad-skip-button"))
        #expect(YouTubeAdSkip.script.contains("button.click()"))
    }
}
