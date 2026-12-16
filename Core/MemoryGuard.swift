import Foundation
import os

/// Garde-fou mémoire : évite de charger deux gros modèles CoreML en même temps (cause n°1 d'OOM / jetsam).
enum MemoryGuard {
    /// Mémoire encore disponible pour ce processus avant que iOS ne le tue.
    static var available: UInt64 { UInt64(os_proc_available_memory()) }

    /// Estimation grossière du pic mémoire par type de tâche (à recalibrer sur iPhone 17 Pro Max réel).
    static func estimatedPeak(for kind: JobKind) -> UInt64 {
        let mb: UInt64 = 1_048_576
        switch kind {
        case .video: return 2_200 * mb        // CineMobile annonce ~1,8 Go de pic + marge
        case .image: return 1_500 * mb
        case .transform: return 900 * mb
        case .tts: return 400 * mb
        case .export: return 300 * mb
        }
    }

    static func check(_ kind: JobKind) throws {
        let need = estimatedPeak(for: kind)
        let avail = available
        // 0 = valeur inconnue (simulateur, processus sans limite) : on ne bloque pas.
        if avail == 0 { return }
        if avail < need { throw DianaError.insufficientMemory(needed: need, available: avail) }
    }
}
