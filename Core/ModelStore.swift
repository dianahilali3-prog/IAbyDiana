import Foundation
import CoreML

/// Emplacement des modèles installés (Application Support/Models/<nom>).
/// Les modèles ne sont PAS embarqués dans l'app (taille du binaire, licences) :
/// ils sont téléchargés au premier usage ou importés via Fichiers.
enum ModelStore {
    static var root: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(for name: String) -> URL { root.appending(path: name) }

    static func isInstalled(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: name).path)
    }

    /// Charge un .mlpackage / .mlmodelc. Les .mlpackage sont compilés une fois puis mis en cache.
    static func loadCoreML(_ name: String, units: MLComputeUnits = .all) throws -> MLModel {
        let src = url(for: name)
        guard FileManager.default.fileExists(atPath: src.path) else { throw DianaError.modelNotInstalled(name) }
        let config = MLModelConfiguration()
        config.computeUnits = units
        if src.pathExtension == "mlmodelc" { return try MLModel(contentsOf: src, configuration: config) }
        // Compilé à côté du fichier source : supprimer le dossier du modèle supprime aussi la version compilée.
        let compiled = src.deletingPathExtension().appendingPathExtension("mlmodelc")
        if !FileManager.default.fileExists(atPath: compiled.path) {
            let tmp = try MLModel.compileModel(at: src)
            try FileManager.default.moveItem(at: tmp, to: compiled)
        }
        return try MLModel(contentsOf: compiled, configuration: config)
    }

    /// Téléchargement depuis Hugging Face (fichier unique).
    static func download(from remote: URL, as name: String,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let (bytes, response) = try await URLSession.shared.bytes(from: remote)
        let total = Double(response.expectedContentLength)
        let dest = url(for: name)
        let tmp = dest.appendingPathExtension("part")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tmp)
        var buffer = Data(); buffer.reserveCapacity(1 << 20)
        var written = 0.0
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 1 << 20 {
                try handle.write(contentsOf: buffer); written += Double(buffer.count); buffer.removeAll(keepingCapacity: true)
                if total > 0 { progress(written / total) }
            }
        }
        try handle.write(contentsOf: buffer); try handle.close()
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        progress(1)
        return dest
    }
}

enum WorkDir {
    static func newFile(_ ext: String, prefix: String = "diana") -> URL {
        let dir = URL.documentsDirectory.appending(path: "Outputs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        return dir.appending(path: "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(6)).\(ext)")
    }

    static func temp(_ ext: String) -> URL {
        URL.temporaryDirectory.appending(path: UUID().uuidString + "." + ext)
    }
}
