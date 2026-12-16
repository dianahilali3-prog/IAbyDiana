import Foundation

// MARK: - Diana Motion : planification des scènes
//
// Moteur vidéo propre à l'app (aucun modèle vidéo) : chaque scène part d'une image IA, puis le moteur
// sépare le sujet du décor, anime caméra, sujet et ambiance, et enchaîne les scènes par morphing.

/// Mouvement de caméra d'une scène.
enum CameraMove: String, CaseIterable, Codable, Sendable {
    case pushIn, pullOut, orbitLeft, orbitRight, craneUp, drift
}

/// Effets d'ambiance, déduits du texte (français et anglais).
enum AmbientEffect: String, CaseIterable, Codable, Sendable {
    case rain, snow, sparkles, embers, bokeh, sunbeams, mist, wind

    /// Mots-clés qui déclenchent l'effet.
    var keywords: [String] {
        switch self {
        case .rain: ["pluie", "pleut", "orage", "averse", "rain", "storm"]
        case .snow: ["neige", "hiver", "flocon", "snow", "winter", "blizzard"]
        case .sparkles: ["magie", "magique", "paillette", "étoile", "fée", "princesse", "scintill", "luciole", "magic", "sparkle", "glitter", "fairy", "star", "firefl"]
        case .embers: ["feu", "flamme", "braise", "volcan", "bougie", "fire", "flame", "ember", "candle"]
        case .bokeh: ["nuit", "ville", "fête", "soirée", "néon", "lumières", "night", "city", "party", "neon", "lights"]
        case .sunbeams: ["soleil", "plage", "été", "aube", "coucher", "lever", "sun", "beach", "summer", "sunset", "sunrise", "dawn"]
        case .mist: ["brume", "brouillard", "forêt", "montagne", "mystère", "fog", "mist", "forest", "mountain", "mystic"]
        case .wind: ["vent", "mer", "océan", "vague", "cheveux", "champ", "wind", "sea", "ocean", "wave", "hair", "field"]
        }
    }
}

/// Une scène à générer puis animer.
struct ScenePlan: Sendable {
    var prompt: String
    var duration: Double
    var camera: CameraMove
    var effects: Set<AmbientEffect>
    var seed: UInt64
}

enum MotionPlanner {
    /// Variantes de cadrage pour enchaîner plusieurs plans d'une même description.
    static let shotVariants = ["", "close-up shot, ", "wide establishing shot, ", "different angle, ", "detail shot, "]

    /// Découpe la demande en scènes : une ligne = une scène ; sinon une scène toutes les ~3,5 s.
    /// La durée totale est respectée (2 à 15 s).
    static func plan(prompt: String, seconds: Double, seedBase: UInt64 = 1000) -> [ScenePlan] {
        let total = min(15, max(2, seconds))
        let lines = prompt.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let count: Int
        if lines.count > 1 { count = lines.count } else { count = max(1, min(5, Int((total / 3.5).rounded()))) }
        let duration = total / Double(count)
        let cameras = CameraMove.allCases
        return (0..<count).map { i in
            let base = lines.isEmpty ? "" : lines[min(i, lines.count - 1)]
            let text = lines.count > 1 ? base : shotVariants[i % shotVariants.count] + base
            return ScenePlan(prompt: text, duration: duration,
                             camera: cameras[(i * 2 + Int(seedBase % 3)) % cameras.count],
                             effects: effects(for: base),
                             seed: seedBase + UInt64(i) * 7919)
        }
    }

    static func effects(for text: String) -> Set<AmbientEffect> {
        let lower = text.lowercased()
        var found = Set(AmbientEffect.allCases.filter { effect in effect.keywords.contains { lower.contains($0) } })
        if found.isEmpty { found = [.wind] }   // toujours un peu de vie dans le décor
        return found
    }
}
