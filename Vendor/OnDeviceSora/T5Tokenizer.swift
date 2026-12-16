import Foundation
import Hub
import Tokenizers

/// Chargement local des fichiers du tokenizer T5 (adapté d'On-device Sora pour swift-transformers 0.1.24).
extension Config {
    init(t5FileURL fileURL: URL) throws {
        let data = try Foundation.Data(contentsOf: fileURL)
        guard var dictionary = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Hub.HubClientError.parse
        }
        dictionary["tokenizer_class"] = "T5Tokenizer"
        var bridged: [NSString: Any] = [:]
        for (key, value) in dictionary { bridged[key as NSString] = value }
        self.init(bridged)
    }
}
