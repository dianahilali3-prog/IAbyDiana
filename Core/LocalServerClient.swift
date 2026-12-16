import Foundation

/// Client du serveur local optionnel (server/main.py).
/// Toutes les requêtes portent un jeton partagé : le serveur est sur le LAN, il ne doit pas être ouvert à tous.
struct LocalServerClient: Sendable {
    let baseURL: URL
    let token: String

    private var session: URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60 * 20   // les générations serveur peuvent être longues
        cfg.timeoutIntervalForResource = 60 * 30
        return URLSession(configuration: cfg)
    }

    func health() async -> Bool {
        var req = URLRequest(url: baseURL.appending(path: "health"))
        req.timeoutInterval = 3
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// POST multipart : champs texte + fichiers ; le serveur renvoie le fichier résultat.
    func postMultipart(_ path: String, fields: [String: String], files: [String: URL], resultExt: String) async throws -> URL {
        let boundary = "diana-\(UUID().uuidString)"
        var req = URLRequest(url: baseURL.appending(path: path))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = WorkDir.temp("multipart")
        FileManager.default.createFile(atPath: body.path, contents: nil)
        let h = try FileHandle(forWritingTo: body)
        func w(_ s: String) throws { try h.write(contentsOf: Data(s.utf8)) }
        for (k, v) in fields {
            try w("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
        }
        for (k, url) in files {
            try w("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"; filename=\"\(url.lastPathComponent)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
            try h.write(contentsOf: try Data(contentsOf: url, options: .mappedIfSafe))
            try w("\r\n")
        }
        try w("--\(boundary)--\r\n")
        try h.close()
        defer { try? FileManager.default.removeItem(at: body) }

        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.upload(for: req, fromFile: body) }
        catch { throw DianaError.serverUnavailable }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw DianaError.serverError(code, String(String(decoding: data, as: UTF8.self).prefix(300)))
        }
        let dest = WorkDir.newFile(resultExt)
        try data.write(to: dest)
        return dest
    }
}
