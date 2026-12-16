import Foundation

/// Journal d'audit local (JSON Lines), jamais transmis à l'extérieur.
/// Trace : consentements, transformations de visage/voix, exports. Aucune donnée biométrique n'y est stockée.
actor AuditLog {
    static let shared = AuditLog()

    struct Entry: Codable {
        let date: Date
        let action: String
        let details: [String: String]
    }

    private let url: URL = {
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "audit.jsonl")
    }()

    func record(_ action: String, _ details: [String: String] = [:]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(Entry(date: .now, action: action, details: details)) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: url)
        }
    }

    func entries() -> [Entry] {
        guard let data = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return data.split(separator: "\n").compactMap { try? dec.decode(Entry.self, from: Data($0.utf8)) }
    }

    var fileURL: URL { url }
}
