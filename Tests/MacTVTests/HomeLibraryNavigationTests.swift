import AppKit
import Testing
@testable import MacTV

@Suite @MainActor
struct HomeLibraryNavigationTests {
    private func makeTV() throws -> (TVController, URL) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("work/tests/navigation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) }
        return (TVController(library: AppLibrary(folder: folder)), folder)
    }

    @Test
    func homeSearchFindsNamesAndWebsiteAddresses() throws {
        let (tv, folder) = try makeTV()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = tv.library.add(name: "My Library", url: URL(string: "https://media.example.com/watch"), bundleID: nil)
        tv.reloadServices()
        tv.openHomeSearch()
        tv.handleHomeSearch(.text("media.example"))
        #expect(tv.homeSearchResults.map(\.name) == ["My Library"])
        tv.handleHomeSearch(.deleteBackward)
        #expect(tv.homeSearch?.query == "media.exampl")
    }

    @Test
    func phoneSearchCommandOpensHomeSearch() throws {
        let (tv, folder) = try makeTV()
        defer { try? FileManager.default.removeItem(at: folder) }
        tv.handle(.searchApps, from: .remote)
        #expect(tv.homeSearch != nil)
    }

    @Test
    func folderBrowserListsAssignedSitesAndReturnsToFolderList() throws {
        let (tv, folder) = try makeTV()
        defer { try? FileManager.default.removeItem(at: folder) }
        let added = tv.library.add(name: "My Library", url: URL(string: "https://media.example.com"), bundleID: nil)
        tv.reloadServices()
        tv.setFolder("Streaming", for: added.id)
        tv.openFolderBrowser()
        #expect(tv.library.folderNames == ["Streaming"])
        tv.handleFolderBrowser(.select)
        #expect(tv.folderBrowser?.selectedFolder == "Streaming")
        #expect(tv.folderServices.map(\.name) == ["My Library"])
        tv.handleFolderBrowser(.back)
        #expect(tv.folderBrowser?.selectedFolder == nil)
    }
}
