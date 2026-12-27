import AppKit
import UniformTypeIdentifiers

struct LibraryExport: Codable {
    enum Error: Swift.Error {
        case tooLarge, unsupportedVersion, invalidData, couldNotSave
    }

    static let maximumBytes = 32 * 1024 * 1024
    static let maximumIconBytes = 4 * 1024 * 1024

    let version: Int
    let saved: AppLibrary.Saved
    let icons: [String: Data]

    func validate() throws {
        guard saved.added.count <= 500,
              Set(saved.added.map(\.id)).count == saved.added.count,
              icons.keys.allSatisfy({ id in saved.added.contains { $0.id == id } }),
              icons.values.reduce(0, { $0 + $1.count }) <= Self.maximumBytes
        else { throw Error.invalidData }

        let builtInIDs = Set(Catalog.services.map(\.id))
        for app in saved.added {
            let safeID = !app.id.isEmpty
                && app.id.count <= 160
                && app.id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            guard safeID, !builtInIDs.contains(app.id),
                  !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  app.name.count <= 120, (app.folderName?.count ?? 0) <= 40
            else { throw Error.invalidData }

            let destinations = [app.url != nil, app.bundleID != nil, app.steamID != nil].filter { $0 }.count
            guard destinations == 1 else { throw Error.invalidData }
            if let url = app.url {
                guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else {
                    throw Error.invalidData
                }
            }
            if let bundleID = app.bundleID, bundleID.isEmpty { throw Error.invalidData }
            if let steamID = app.steamID, steamID.isEmpty { throw Error.invalidData }
        }

        for data in icons.values {
            guard data.count <= Self.maximumIconBytes,
                  data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
                  NSImage(data: data) != nil
            else { throw Error.invalidData }
        }
    }
}

@MainActor
extension TVController {
    func exportAppLibrary() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Mac TV Library.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try library.exportData().write(to: url, options: .atomic)
            showToast(String(localized: "Home screen exported."))
        } catch {
            showToast(String(localized: "Couldn't export the home screen: \(error.localizedDescription)"))
        }
    }

    func importAppLibrary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: "Replace this profile's home screen?")
        alert.informativeText = String(localized: "This replaces its app list, order, folders and favourites.")
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try library.importData(Data(contentsOf: url))
            reloadServices()
            showToast(String(localized: "Home screen imported."))
        } catch {
            showToast(String(localized: "Couldn't import that home screen: \(error.localizedDescription)"))
        }
    }
}
