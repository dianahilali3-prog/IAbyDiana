import Foundation

enum DianaError: LocalizedError {
    case modelNotInstalled(String)
    case serverUnavailable
    case serverError(Int, String)
    case noFaceFound
    case noVideoTrack
    case writerFailed(String)
    case consentMissing
    case insufficientMemory(needed: UInt64, available: UInt64)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let name):
            return "Le modèle « \(name) » n'est pas installé. Ajoutez-le dans Réglages › Modèles, ou activez le serveur local."
        case .serverUnavailable:
            return "Serveur local injoignable. Vérifiez qu'il tourne sur le même Wi-Fi."
        case .serverError(let code, let msg):
            return "Erreur serveur (\(code)) : \(msg)"
        case .noFaceFound:
            return "Aucun visage détecté dans l'image de référence."
        case .noVideoTrack:
            return "Cette vidéo ne contient pas de piste image."
        case .writerFailed(let msg):
            return "Échec de l'écriture vidéo : \(msg)"
        case .consentMissing:
            return "Le consentement de la personne concernée doit être confirmé avant la transformation."
        case .insufficientMemory(let needed, let available):
            return "Mémoire insuffisante (\(needed / 1_048_576) Mo requis, \(available / 1_048_576) Mo libres). Fermez d'autres apps ou attendez la fin des tâches."
        case .unsupported(let msg):
            return msg
        }
    }
}
