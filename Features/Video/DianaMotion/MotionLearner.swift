import Foundation

/// Réglages du moteur Diana Motion (tous entre 0 et 1).
struct MotionParams: Codable, Sendable, Equatable {
    var camera: Double = 0.5        // ampleur des mouvements de caméra
    var subject: Double = 0.5       // vie du sujet (respiration, balancement)
    var ambient: Double = 0.5       // ondulation du décor (vent, eau, feuillage)
    var particles: Double = 0.5     // densité des particules (pluie, neige, étincelles…)
    var light: Double = 0.5         // lumière, reflets et halos
    var transition: Double = 0.5    // durée des transitions entre scènes
    var grade: Double = 0.5         // intensité de l'étalonnage couleur

    static let keys: [WritableKeyPath<MotionParams, Double>] = [\.camera, \.subject, \.ambient, \.particles, \.light, \.transition, \.grade]

    func clamped() -> MotionParams {
        var p = self
        for k in Self.keys { p[keyPath: k] = min(1, max(0, p[keyPath: k])) }
        return p
    }
}

/// Auto-amélioration : le moteur essaie à chaque vidéo une variante de ses réglages, puis apprend de
/// tes 👍/👎. Les réglages aimés deviennent la nouvelle référence ; l'exploration diminue avec le temps.
/// (Recherche locale guidée par les préférences, mémorisée sur l'iPhone.)
final class MotionLearner: @unchecked Sendable {
    static let shared = MotionLearner()

    private struct State: Codable {
        var mean = MotionParams()
        var ratings = 0
        var pending: [String: MotionParams] = [:]   // nom du fichier vidéo → réglages utilisés
        var rated: Set<String> = []
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key = "dianaMotion.learner"
    private var state: State

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(State.self, from: data) {
            state = s
        } else {
            state = State()
        }
    }

    var current: MotionParams { lock.withLock { state.mean } }
    var ratingsCount: Int { lock.withLock { state.ratings } }

    /// Variante à essayer pour la prochaine vidéo.
    func sample(using rng: inout some RandomNumberGenerator) -> MotionParams {
        lock.withLock {
            let spread = max(0.05, 0.25 / (1 + Double(state.ratings) / 6))
            var p = state.mean
            for k in MotionParams.keys { p[keyPath: k] += Double.random(in: -spread...spread, using: &rng) }
            return p.clamped()
        }
    }

    func sample() -> MotionParams {
        var rng = SystemRandomNumberGenerator()
        return sample(using: &rng)
    }

    func register(_ params: MotionParams, for video: URL) {
        lock.withLock {
            state.pending[video.lastPathComponent] = params
            if state.pending.count > 200 { state.pending.removeAll() }
            save()
        }
    }

    func canRate(_ video: URL) -> Bool {
        lock.withLock { state.pending[video.lastPathComponent] != nil && !state.rated.contains(video.lastPathComponent) }
    }

    /// 👍 : la référence se rapproche des réglages de cette vidéo. 👎 : elle s'en éloigne un peu.
    func feedback(for video: URL, liked: Bool) {
        lock.withLock {
            let name = video.lastPathComponent
            guard let tried = state.pending[name], !state.rated.contains(name) else { return }
            let rate = liked ? 0.5 : -0.25
            var m = state.mean
            for k in MotionParams.keys { m[keyPath: k] += rate * (tried[keyPath: k] - m[keyPath: k]) }
            state.mean = m.clamped()
            state.ratings += 1
            state.rated.insert(name)
            save()
        }
    }

    func reset() {
        lock.withLock { state = State(); save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }
}
