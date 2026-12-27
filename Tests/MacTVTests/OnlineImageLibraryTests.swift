import Foundation
import Testing
@testable import MacTV

@Suite @MainActor
struct OnlineImageLibraryTests {
    @Test
    func themesCoverTheRequestedCategoriesAndRotationIsTenMinutes() {
        #expect(OnlineImageTheme.allCases.count == 9)
        #expect(CommonsImageLibrary.rotationInterval == .seconds(600))
    }

    @Test
    func commonsResultsRequireReusableLicensesAndSafeWikimediaURLs() throws {
        let data = Data(
            """
            {
              "query": {
                "pages": [
                  {
                    "title": "File:Sun.jpg",
                    "imageinfo": [{
                      "thumburl": "https://upload.wikimedia.org/sun.jpg",
                      "descriptionurl": "https://commons.wikimedia.org/wiki/File:Sun.jpg",
                      "extmetadata": {
                        "LicenseShortName": {"value": "CC BY-SA 4.0"},
                        "LicenseUrl": {"value": "https://creativecommons.org/licenses/by-sa/4.0/"},
                        "Artist": {"value": "<span>A &amp; B</span>"},
                        "ImageDescription": {"value": "<b>Sun</b>"}
                      }
                    }]
                  },
                  {
                    "title": "File:Restricted.jpg",
                    "imageinfo": [{
                      "thumburl": "https://upload.wikimedia.org/restricted.jpg",
                      "descriptionurl": "https://commons.wikimedia.org/wiki/File:Restricted.jpg",
                      "extmetadata": {"LicenseShortName": {"value": "CC BY-NC 4.0"}}
                    }]
                  },
                  {
                    "title": "File:Untrusted.jpg",
                    "imageinfo": [{
                      "thumburl": "https://images.example.invalid/image.jpg",
                      "descriptionurl": "https://commons.wikimedia.org/wiki/File:Untrusted.jpg",
                      "extmetadata": {"LicenseShortName": {"value": "CC0"}}
                    }]
                  }
                ]
              }
            }
            """.utf8
        )

        let candidates = try CommonsImageLibrary.candidates(from: data, theme: .nature)

        #expect(candidates.count == 1)
        #expect(candidates[0].title == "Sun")
        #expect(candidates[0].artist == "A & B")
        #expect(candidates[0].license == "CC BY-SA 4.0")
        #expect(candidates[0].licenseURL?.host() == "creativecommons.org")
        #expect(candidates[0].theme == .nature)
    }

    @Test
    func commonsApiErrorsAreNotTreatedAsEmptySearchResults() {
        let data = Data(#"{"error":{"code":"cirrussearch-too-busy-error","info":"Search is busy"}}"#.utf8)
        #expect(throws: CommonsImageLibrary.Failure.self) {
            try CommonsImageLibrary.candidates(from: data, theme: .nature)
        }
    }

    @Test
    func onlineImageThemePreferenceIsPersisted() throws {
        let suite = "online-image-themes-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = Preferences(defaults: defaults)
        preferences.onlineImageThemes = [OnlineImageTheme.nature.rawValue, OnlineImageTheme.space.rawValue]

        #expect(Preferences(defaults: defaults).onlineImageThemes == ["nature", "space"])
    }
}
