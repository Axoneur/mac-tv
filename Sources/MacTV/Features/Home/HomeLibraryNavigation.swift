import SwiftUI

struct HomeSearch: Equatable {
    var query = ""
    var selected = 0
}

struct FolderBrowser: Equatable {
    var selectedFolder: String?
    var selected = 0
}

extension TVController {
    var homeSearchResults: [Service] {
        let query = homeSearch?.query.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else { return [] }
        return arrangedServices.filter { service in
            if service.name.localizedCaseInsensitiveContains(query) || service.id.localizedCaseInsensitiveContains(query) {
                return true
            }
            if case .web(let url) = service.kind {
                return url.absoluteString.localizedCaseInsensitiveContains(query)
            }
            return false
        }
    }

    var folderServices: [Service] {
        guard let folder = folderBrowser?.selectedFolder else { return [] }
        return arrangedServices.filter { $0.folderName == folder }
    }

    func openHomeSearch() {
        homeSearch = HomeSearch()
        closeOnScreenKeyboard()
    }

    func openFolderBrowser() {
        folderBrowser = FolderBrowser(selectedFolder: nil)
    }

    func handleHomeSearch(_ command: RemoteCommand) {
        guard var search = homeSearch else { return }
        let results = homeSearchResults
        switch command {
        case .back:
            homeSearch = nil
        case .text(let text):
            search.query += text.replacingOccurrences(of: "\n", with: "")
            search.selected = 0
            homeSearch = search
            if text.hasSuffix("\n"), !homeSearchResults.isEmpty {
                handleHomeSearch(.select)
            }
        case .deleteBackward:
            if !search.query.isEmpty { search.query.removeLast() }
            search.selected = 0
            homeSearch = search
        case .move(.up):
            search.selected = max(0, search.selected - 1)
            homeSearch = search
        case .move(.down):
            search.selected = min(search.selected + 1, max(results.count - 1, 0))
            homeSearch = search
        case .select:
            guard results.indices.contains(search.selected) else { return }
            homeSearch = nil
            open(results[search.selected])
        default:
            break
        }
    }

    func handleFolderBrowser(_ command: RemoteCommand) {
        guard var browser = folderBrowser else { return }
        if browser.selectedFolder != nil {
            let apps = folderServices
            switch command {
            case .back:
                browser.selectedFolder = nil
                browser.selected = 0
                folderBrowser = browser
            case .move(.up):
                browser.selected = max(0, browser.selected - 1)
                folderBrowser = browser
            case .move(.down):
                browser.selected = min(browser.selected + 1, max(apps.count - 1, 0))
                folderBrowser = browser
            case .select:
                guard apps.indices.contains(browser.selected) else { return }
                folderBrowser = nil
                open(apps[browser.selected])
            default:
                break
            }
        } else {
            let folders = library.folderNames
            switch command {
            case .back:
                folderBrowser = nil
            case .move(.up):
                browser.selected = max(0, browser.selected - 1)
                folderBrowser = browser
            case .move(.down):
                browser.selected = min(browser.selected + 1, max(folders.count - 1, 0))
                folderBrowser = browser
            case .select:
                guard folders.indices.contains(browser.selected) else { return }
                browser.selectedFolder = folders[browser.selected]
                browser.selected = 0
                folderBrowser = browser
            default:
                break
            }
        }
    }
}

struct HomeSearchSheet: View {
    @ObservedObject var tv: TVController
    @Environment(\.canvasSize) private var canvas

    var body: some View {
        let search = tv.homeSearch ?? HomeSearch()
        let results = tv.homeSearchResults
        VStack(alignment: .leading, spacing: 24) {
            Text("Search apps").font(.tv(.title3, emphasized: true))
            Text(search.query.isEmpty ? "Type an app, site, or web address" : search.query)
                .font(.tv(.body))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
            if search.query.isEmpty {
                Text("Start typing to find an app or website.").font(.tv(.caption1)).opacity(0.65)
            } else if results.isEmpty {
                Text("No matching apps.").font(.tv(.caption1)).opacity(0.65)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, service in
                        Button {
                            tv.homeSearch?.selected = index
                            tv.handleHomeSearch(.select)
                        } label: {
                            HStack {
                                Text(service.name).font(.tv(.body))
                                Spacer()
                                if case .web(let url) = service.kind {
                                    Text(url.host() ?? url.absoluteString)
                                        .font(.tv(.caption2)).opacity(0.55).lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 20)
                            .frame(height: 58)
                            .foregroundStyle(tv.homeSearch?.selected == index ? .black : .white)
                            .background(tv.homeSearch?.selected == index ? Color.white : Color.white.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            InputHintsBar(tv: tv, actions: [.moveVertical("Choose"), .select("Open"), .back("Close")])
        }
        .padding(48)
        .frame(width: 1000)
        .tvPanel(in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        .foregroundStyle(.white)
        .frame(width: canvas.width, height: canvas.height)
    }
}

struct FolderBrowserSheet: View {
    @ObservedObject var tv: TVController
    @Environment(\.canvasSize) private var canvas

    var body: some View {
        let folders = tv.library.folderNames
        let browser = tv.folderBrowser ?? FolderBrowser(selectedFolder: nil)
        let entries = browser.selectedFolder == nil ? folders : tv.folderServices.map(\.name)
        VStack(alignment: .leading, spacing: 24) {
            Text(browser.selectedFolder ?? String(localized: "Folders"))
                .font(.tv(.title3, emphasized: true))
            if entries.isEmpty {
                Text(browser.selectedFolder == nil
                     ? String(localized: "No folders yet. Create one in Arrange Apps.")
                     : String(localized: "This folder is empty."))
                    .font(.tv(.caption1)).opacity(0.65)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, title in
                        Button {
                            tv.folderBrowser?.selected = index
                            tv.handleFolderBrowser(.select)
                        } label: {
                            Text(title)
                                .font(.tv(.body))
                                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                                .padding(.horizontal, 20)
                                .foregroundStyle(browser.selected == index ? .black : .white)
                                .background(browser.selected == index ? Color.white : Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            InputHintsBar(tv: tv, actions: [.moveVertical("Choose"), .select("Open"), .back("Back")])
        }
        .padding(48)
        .frame(width: 900)
        .tvPanel(in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        .foregroundStyle(.white)
        .frame(width: canvas.width, height: canvas.height)
    }
}
