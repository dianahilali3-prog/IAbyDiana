import Foundation

/// Accès Internet de l'agent. Aucune donnée personnelle n'est envoyée : seule la requête de recherche.
struct WebSearchResult: Codable, Sendable, Hashable {
    let title: String
    let url: String
    let snippet: String
}

struct ImageResult: Codable, Sendable, Hashable, Identifiable {
    var id: String { url }
    let title: String
    let url: String          // URL directe du fichier
    let thumbnail: String
    let license: String
    let author: String
}

enum WebTools {
    /// User-Agent descriptif, comme le demande la politique de Wikimedia (sans donnée personnelle).
    private static let ua = "IAbyDiana/1.0 (personal iOS app; CFNetwork)"

    enum WebError: LocalizedError {
        case http(Int), notJSON(String)
        var errorDescription: String? {
            switch self {
            case .http(let c): "Le service de recherche a répondu avec l'erreur \(c). Réessaie dans un moment."
            case .notJSON(let m): "Réponse inattendue du service de recherche : \(m.prefix(120))"
            }
        }
    }

    /// GET JSON via une API officielle, avec gestion des erreurs (limite de débit, page d'erreur HTML…).
    static func getJSON(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw WebError.http(code) }
        guard let first = data.first(where: { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }),
              first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
        else { throw WebError.notJSON(String(decoding: data.prefix(200), as: UTF8.self)) }
        return data
    }

    /// Recherche d'informations par API officielles uniquement (pas de scraping) :
    /// 1. Wikipédia (langue détectée : arabe si le texte contient des caractères arabes, sinon français) ;
    /// 2. DuckDuckGo Instant Answer (définitions, résumés).
    /// Limite assumée : ce n'est pas un moteur de recherche généraliste (peu d'actualités très récentes).
    static func search(_ query: String, limit: Int = 5) async throws -> [WebSearchResult] {
        let query = imageSubject(query)
        let lang = query.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) } ? "ar" : "fr"
        async let wiki = try? wikipedia(query, lang: lang, limit: limit)
        async let ia = try? instantAnswer(query)
        let results = ((await ia) ?? []) + ((await wiki) ?? [])
        if results.isEmpty, lang == "fr", let en = try? await wikipedia(query, lang: "en", limit: limit), !en.isEmpty { return en }
        return Array(results.prefix(limit))
    }

    static func wikipedia(_ query: String, lang: String, limit: Int) async throws -> [WebSearchResult] {
        var c = URLComponents(string: "https://\(lang).wikipedia.org/w/rest.php/v1/search/page")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "limit", value: "\(limit)")]
        return try parseWikipedia(try await getJSON(c.url!), lang: lang)
    }

    static func parseWikipedia(_ data: Data, lang: String) throws -> [WebSearchResult] {
        struct Resp: Decodable { let pages: [Page] }
        struct Page: Decodable { let key: String; let title: String; let excerpt: String?; let description: String? }
        return try JSONDecoder().decode(Resp.self, from: data).pages.map { p in
            let excerpt = stripTags(p.excerpt ?? "")
            let snippet = [p.description, excerpt.isEmpty ? nil : excerpt].compactMap { $0 }.joined(separator: " — ")
            let key = p.key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p.key
            return WebSearchResult(title: p.title, url: "https://\(lang).wikipedia.org/wiki/\(key)", snippet: snippet)
        }
    }

    static func instantAnswer(_ query: String) async throws -> [WebSearchResult] {
        var c = URLComponents(string: "https://api.duckduckgo.com/")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "format", value: "json"),
                        .init(name: "no_html", value: "1"), .init(name: "skip_disambig", value: "1")]
        return try parseInstantAnswer(try await getJSON(c.url!), query: query)
    }

    static func parseInstantAnswer(_ data: Data, query: String) throws -> [WebSearchResult] {
        struct IA: Decodable { let AbstractText: String?; let AbstractURL: String?; let Heading: String? }
        let ia = try JSONDecoder().decode(IA.self, from: data)
        guard let text = ia.AbstractText, !text.isEmpty else { return [] }
        return [WebSearchResult(title: ia.Heading ?? query, url: ia.AbstractURL ?? "", snippet: text)]
    }

    /// Recherche d'images sur Wikimedia Commons : API publique stable, licences explicites (CC / domaine public).
    /// Choix délibéré plutôt que le scraping d'images de moteurs de recherche (droits d'auteur inconnus,
    /// conditions d'utilisation, et risque d'utiliser le visage de quelqu'un sans son accord).
    /// Retire les tournures de demande (« cherche une image de… ») pour ne garder que le sujet.
    static func imageSubject(_ text: String) -> String {
        var t = text.lowercased()
        for p in ["cherche-moi", "cherche", "trouve-moi", "trouve", "montre-moi", "montre", "une image de", "une image d'",
                  "des images de", "des images d'", "une photo de", "une photo d'", "des photos de", "image de", "photo de",
                  "des informations sur", "des infos sur", "informations sur", "infos sur", "dis-moi", "parle-moi de",
                  "s'il te plaît", "stp"] {
            t = t.replacingOccurrences(of: p, with: " ")
        }
        let cleaned = t.split(whereSeparator: { $0.isWhitespace || $0 == "?" || $0 == "!" || $0 == "." }).joined(separator: " ")
        return cleaned.isEmpty ? text : cleaned
    }

    static func searchImages(_ query: String, limit: Int = 12) async throws -> [ImageResult] {
        let query = imageSubject(query)
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [
            .init(name: "action", value: "query"), .init(name: "format", value: "json"),
            .init(name: "generator", value: "search"), .init(name: "gsrnamespace", value: "6"),
            .init(name: "gsrsearch", value: "filetype:bitmap " + query), .init(name: "gsrlimit", value: "\(limit)"),
            .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url|extmetadata"),
            .init(name: "iiurlwidth", value: "400"),
        ]
        return try parseCommons(try await getJSON(c.url!))
    }

    static func parseCommons(_ data: Data) throws -> [ImageResult] {
        struct Resp: Decodable { let query: Q? }
        struct Q: Decodable { let pages: [String: Page] }
        struct Page: Decodable { let title: String; let imageinfo: [Info]? }
        struct Info: Decodable { let url: String; let thumburl: String?; let extmetadata: [String: Meta]? }
        struct Meta: Decodable {
            let value: String?
            enum K: String, CodingKey { case value }
            // Certaines valeurs ne sont pas des chaînes : on les ignore au lieu de faire échouer tout le décodage.
            init(from d: Decoder) throws { value = try? d.container(keyedBy: K.self).decode(String.self, forKey: .value) }
        }
        let resp = try JSONDecoder().decode(Resp.self, from: data)
        return (resp.query?.pages.values.map { $0 } ?? []).compactMap { p in
            guard let info = p.imageinfo?.first else { return nil }
            return ImageResult(title: p.title.replacingOccurrences(of: "File:", with: ""),
                               url: info.url, thumbnail: info.thumburl ?? info.url,
                               license: info.extmetadata?["LicenseShortName"]?.value ?? "?",
                               author: stripTags(info.extmetadata?["Artist"]?.value ?? "?"))
        }
    }

    /// Télécharge une image dans la bibliothèque de références (utilisable par Vidéo / Images / Transformation).
    static func download(_ image: ImageResult) async throws -> URL {
        guard let url = URL(string: image.url), url.scheme == "https" else { throw DianaError.unsupported("URL invalide") }
        var req = URLRequest(url: url); req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.mimeType?.hasPrefix("image/") == true, data.count < 40_000_000
        else { throw DianaError.unsupported("Le fichier n'est pas une image valide.") }
        let dir = ReferenceLibrary.folder
        let dest = dir.appending(path: UUID().uuidString + "." + (url.pathExtension.isEmpty ? "jpg" : url.pathExtension))
        try data.write(to: dest)
        // Attribution conservée à côté du fichier (obligatoire pour les licences CC-BY).
        try "\(image.title)\nAuteur : \(image.author)\nLicence : \(image.license)\nSource : \(image.url)\n"
            .write(to: dest.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        return dest
    }

    /// Lecture d'une page (texte brut tronqué) pour approfondir un résultat.
    static func fetchText(_ urlString: String, maxChars: Int = 4000) async throws -> String {
        guard let url = URL(string: urlString), url.scheme == "https" else { return "" }
        var req = URLRequest(url: url); req.setValue(ua, forHTTPHeaderField: "User-Agent"); req.timeoutInterval = 10
        let (data, _) = try await URLSession.shared.data(for: req)
        var html = String(decoding: data.prefix(2_000_000), as: UTF8.self)
        html = html.replacing(#/<script[\s\S]*?<\/script>|<style[\s\S]*?<\/style>/#, with: " ")
        return String(stripTags(html).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maxChars))
    }

    static func stripTags(_ s: String) -> String {
        s.replacing(#/<[^>]+>/#, with: "")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ReferenceLibrary {
    static var folder: URL {
        let d = URL.documentsDirectory.appending(path: "References", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func all() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { ["jpg", "jpeg", "png", "webp", "heic"].contains($0.pathExtension.lowercased()) }
    }
}
