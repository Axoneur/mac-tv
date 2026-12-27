import Foundation

enum MusicSource {
    static func load(from fileURL: URL) -> URL? {
        guard let contents = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let address = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !address.contains(where: \.isNewline),
              let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        return components.url
    }
}
