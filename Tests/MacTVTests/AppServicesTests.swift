import Foundation
import Testing
@testable import MacTV

@Suite @MainActor
struct AppServicesTests {
    init() { AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) } }

    @Test func configuredMusicSourceAddsAPrimaryWebTile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("work/tests/music-\(UUID().uuidString)")
        let suite = "MacTV.AppServicesMusicTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var services = AppServices()
        services.preferences = Preferences(defaults: defaults)
        services.musicSourceURL = try #require(URL(string: "https://music.example.org/listen"))
        let tv = TVController(library: AppLibrary(folder: folder), services: services)
        let music = try #require(tv.services.first { $0.id == "music-source" })
        #expect(music.name == "Music")
        #expect(music.kind == .web(try #require(URL(string: "https://music.example.org/listen"))))
        #expect(tv.services.firstIndex(where: { $0.id == "music-source" }) == 5)
    }

    @Test func settingsGoToThePreferencesTheTVWasGiven() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("work/tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "MacTV.AppServicesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = Preferences(defaults: defaults)
        var services = AppServices()
        services.preferences = preferences
        let tv = TVController(library: AppLibrary(folder: folder), services: services)
        let sharedSkip = Preferences.shared.autoSkip

        tv.autoSkip = !preferences.autoSkip
        #expect(defaults.object(forKey: "autoSkip") as? Bool == tv.autoSkip)
        #expect(Preferences.shared.autoSkip == sharedSkip)
        #expect(tv.preferences === preferences)
    }
}
