import AppKit
import ImageIO

enum OnlineImageTheme: String, CaseIterable, Codable, Hashable, Identifiable {
    case nature, oceans, space, architecture, animals, art, abstract, travel, science

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nature: String(localized: "Nature and landscapes")
        case .oceans: String(localized: "Oceans and underwater")
        case .space: String(localized: "Space and astronomy")
        case .architecture: String(localized: "Architecture and cities")
        case .animals: String(localized: "Animals")
        case .art: String(localized: "Art and illustration")
        case .abstract: String(localized: "Abstract and color")
        case .travel: String(localized: "Travel and places")
        case .science: String(localized: "Science and technology")
        }
    }

    var searchTerms: String {
        switch self {
        case .nature: "nature landscape mountain forest"
        case .oceans: "ocean underwater coral reef"
        case .space: "space astronomy galaxy nebula"
        case .architecture: "architecture city building"
        case .animals: "wildlife animals birds"
        case .art: "art illustration painting"
        case .abstract: "abstract art color"
        case .travel: "travel landmark landscape"
        case .science: "science technology laboratory"
        }
    }
}

struct OnlineScreenSaverImage: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let license: String
    let licenseURL: URL?
    let sourceURL: URL
    let imageURL: URL
    let localURL: URL
    let theme: OnlineImageTheme
    let displayedAt: Date
}

@MainActor
final class CommonsImageLibrary {
    enum Failure: Error {
        case noThemes, noImages, invalidResponse, imageTooLarge
    }

    private struct Metadata: Decodable {
        let value: String?
    }

    private struct ImageInfo: Decodable {
        let thumburl: URL?
        let descriptionurl: URL?
        let extmetadata: [String: Metadata]?
    }

    private struct Page: Decodable {
        let title: String
        let imageinfo: [ImageInfo]?
    }

    private struct Query: Decodable {
        let pages: [Page]?
    }

    private struct SearchResponse: Decodable {
        let query: Query?
        let error: APIError?
    }

    private struct APIError: Decodable {
        let info: String?
    }

    struct Candidate {
        let id: String
        let title: String
        let artist: String
        let license: String
        let licenseURL: URL?
        let sourceURL: URL
        let imageURL: URL
        let theme: OnlineImageTheme
    }

    private struct CachedRecord: Codable {
        let id: String
        let title: String
        let artist: String
        let license: String
        let licenseURL: URL?
        let sourceURL: URL
        let imageURL: URL
        let fileName: String
        let theme: OnlineImageTheme
    }

    static let rotationInterval: Duration = .seconds(600)
    private static let maximumImageBytes = 8 * 1024 * 1024
    private static let maximumCacheEntries = 12

    private let session: URLSession?
    private let cacheDirectory: URL
    private var records: [CachedRecord]
    private var recentlyShown = Set<String>()

    static let shared = CommonsImageLibrary()

    init(session: URLSession? = nil, cacheDirectory: URL = AppFolder.url.appendingPathComponent("Online Images", isDirectory: true)) {
        self.session = session
        self.cacheDirectory = cacheDirectory
        records = (try? Data(contentsOf: cacheDirectory.appendingPathComponent("index.json")))
            .flatMap { try? JSONDecoder().decode([CachedRecord].self, from: $0) } ?? []
        records = records.filter { Self.cacheFile($0, in: cacheDirectory).map { FileManager.default.fileExists(atPath: $0.path) } == true }
    }

    func nextImage(themes: [OnlineImageTheme]) async throws -> OnlineScreenSaverImage {
        guard !themes.isEmpty else { throw Failure.noThemes }
        let theme = themes.randomElement()!

        do {
            let candidates = try await search(theme)
            var unseen = candidates.filter { !recentlyShown.contains($0.id) }
            if unseen.isEmpty {
                recentlyShown.removeAll(keepingCapacity: true)
                unseen = candidates
            }
            var lastError: Error?
            for candidate in unseen.shuffled().prefix(4) {
                do {
                    let image = try await download(candidate)
                    recentlyShown.insert(candidate.id)
                    return image
                } catch {
                    lastError = error
                }
            }
            throw lastError ?? Failure.noImages
        } catch {
            if let cached = cachedImage(for: themes) {
                Log.app.error("Using a cached screensaver image after an online refresh failed: \(error.localizedDescription, privacy: .public)")
                return cached
            }
            throw error
        }
    }

    private func search(_ theme: OnlineImageTheme) async throws -> [Candidate] {
        var components = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: "\(theme.searchTerms) filetype:bitmap"),
            URLQueryItem(name: "gsrnamespace", value: "6"),
            URLQueryItem(name: "gsrlimit", value: "30"),
            URLQueryItem(name: "prop", value: "imageinfo"),
            URLQueryItem(name: "iiprop", value: "url|extmetadata"),
            URLQueryItem(name: "iiurlwidth", value: "2560"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2"),
            URLQueryItem(name: "maxlag", value: "5")
        ]
        guard let url = components.url else { throw Failure.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await activeSession().data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              data.count <= 4 * 1024 * 1024 else { throw Failure.invalidResponse }
        return try Self.candidates(from: data, theme: theme)
    }

    private func download(_ candidate: Candidate) async throws -> OnlineScreenSaverImage {
        var request = URLRequest(url: candidate.imageURL)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await activeSession().data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              data.count <= Self.maximumImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw Failure.imageTooLarge }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let fileName = "\(UUID().uuidString).image"
        let localURL = cacheDirectory.appendingPathComponent(fileName)
        try data.write(to: localURL, options: .atomic)
        let record = CachedRecord(
            id: candidate.id,
            title: candidate.title,
            artist: candidate.artist,
            license: candidate.license,
            licenseURL: candidate.licenseURL,
            sourceURL: candidate.sourceURL,
            imageURL: candidate.imageURL,
            fileName: fileName,
            theme: candidate.theme
        )
        do {
            try save(record)
        } catch {
            try? FileManager.default.removeItem(at: localURL)
            throw error
        }
        return Self.image(record, in: cacheDirectory)
    }

    private func save(_ record: CachedRecord) throws {
        let oldRecords = records
        let updated = [record] + records.filter { $0.id != record.id }
        let retained = Array(updated.prefix(Self.maximumCacheEntries))
        let retainedFileNames = Set(retained.map(\.fileName))
        try JSONEncoder().encode(retained).write(to: cacheDirectory.appendingPathComponent("index.json"), options: .atomic)
        records = retained
        for obsolete in oldRecords where !retainedFileNames.contains(obsolete.fileName) {
            if let url = Self.cacheFile(obsolete, in: cacheDirectory) { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func activeSession() async throws -> URLSession {
        if let session { return session }
        return try await AppNetwork.shared.session()
    }

    private func cachedImage(for themes: [OnlineImageTheme]) -> OnlineScreenSaverImage? {
        let allowed = Set(themes)
        func isAvailable(_ record: CachedRecord) -> Bool {
            guard allowed.contains(record.theme),
                  let image = Self.cacheFile(record, in: cacheDirectory) else { return false }
            return FileManager.default.fileExists(atPath: image.path)
        }
        guard let record = records.first(where: { isAvailable($0) && !recentlyShown.contains($0.id) })
                ?? records.first(where: isAvailable) else { return nil }
        recentlyShown.insert(record.id)
        return Self.image(record, in: cacheDirectory)
    }

    private static func cacheFile(_ record: CachedRecord, in folder: URL) -> URL? {
        guard URL(fileURLWithPath: record.fileName).lastPathComponent == record.fileName else { return nil }
        return folder.appendingPathComponent(record.fileName)
    }

    private static func image(_ record: CachedRecord, in folder: URL) -> OnlineScreenSaverImage {
        OnlineScreenSaverImage(
            id: record.id,
            title: record.title,
            artist: record.artist,
            license: record.license,
            licenseURL: record.licenseURL,
            sourceURL: record.sourceURL,
            imageURL: record.imageURL,
            localURL: folder.appendingPathComponent(record.fileName),
            theme: record.theme,
            displayedAt: Date()
        )
    }

    static func candidates(from data: Data, theme: OnlineImageTheme) throws -> [Candidate] {
        let response = try JSONDecoder().decode(SearchResponse.self, from: data)
        if response.error != nil { throw Failure.invalidResponse }
        return (response.query?.pages ?? []).compactMap { page in
            guard let info = page.imageinfo?.first,
                  let thumb = info.thumburl, thumb.scheme?.lowercased() == "https",
                  thumb.host()?.lowercased() == "upload.wikimedia.org",
                  let source = info.descriptionurl, source.scheme?.lowercased() == "https",
                  source.host()?.lowercased() == "commons.wikimedia.org",
                  let metadata = info.extmetadata,
                  let license = clean(metadata["LicenseShortName"]?.value),
                  reusable(license) else { return nil }
            let artist = clean(metadata["Artist"]?.value) ?? clean(metadata["Credit"]?.value)
                ?? String(localized: "Creator not listed")
            let title = clean(metadata["ImageDescription"]?.value)
                ?? page.title.replacingOccurrences(of: "File:", with: "").replacingOccurrences(of: "_", with: " ")
            let licenseURL = metadata["LicenseUrl"]?.value
                .flatMap(URL.init(string:))
                .flatMap { url -> URL? in
                    guard url.scheme?.lowercased() == "https",
                          url.host()?.lowercased() == "creativecommons.org" else { return nil }
                    return url
                }
            return Candidate(
                id: page.title,
                title: String(title.prefix(160)),
                artist: String(artist.prefix(120)),
                license: String(license.prefix(60)),
                licenseURL: licenseURL,
                sourceURL: source,
                imageURL: thumb,
                theme: theme
            )
        }
    }

    private static func reusable(_ license: String) -> Bool {
        let value = license.lowercased()
        guard !value.contains("noncommercial"), !value.contains("-nc"),
              !value.contains("no derivatives"), !value.contains("-nd") else { return false }
        return value.contains("cc by") || value.contains("cc0") || value.contains("public domain")
    }

    private static func clean(_ html: String?) -> String? {
        guard let html else { return nil }
        let noTags = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let text = noTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static var userAgent: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "MacTV/\(version) (https://github.com/Arunprakaash/mac-tv)"
    }
}
