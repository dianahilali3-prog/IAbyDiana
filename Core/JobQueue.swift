import Foundation
import SwiftUI

enum JobKind: String, Codable, Sendable {
    case video, image, transform, tts, export

    /// Les tâches "lourdes" chargent un gros modèle : une seule à la fois sur iPhone.
    var isHeavy: Bool { self == .video || self == .image || self == .transform }
}

enum JobState: Equatable {
    case pending
    case running(progress: Double)
    case done(URL)
    case failed(String)
    case cancelled
}

@MainActor
final class Job: ObservableObject, Identifiable {
    let id = UUID()
    let kind: JobKind
    let title: String
    @Published var state: JobState = .pending
    fileprivate var task: Task<Void, Never>?

    init(kind: JobKind, title: String) {
        self.kind = kind
        self.title = title
    }

    func cancel() { task?.cancel(); state = .cancelled }
}

/// Sémaphore asynchrone : limite le nombre de tâches lourdes simultanées.
actor AsyncLimiter {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(permits: Int) { self.permits = permits }

    func acquire() async {
        if permits > 0 { permits -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { permits += 1 } else { waiters.removeFirst().resume() }
    }
}

/// File d'attente multi-prompts.
/// - Toutes les tâches sont acceptées immédiatement (l'UI montre « en attente »).
/// - Les tâches lourdes passent une par une (modèles de 1–2 Go chacun) ; les légères en parallèle.
/// - Avant chaque tâche lourde, on vérifie la mémoire disponible.
@MainActor
final class JobQueue: ObservableObject {
    @Published private(set) var jobs: [Job] = []
    private let heavy = AsyncLimiter(permits: 1)
    private let light = AsyncLimiter(permits: 3)

    typealias Work = @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async throws -> URL

    @discardableResult
    func enqueue(kind: JobKind, title: String, work: @escaping Work) -> Job {
        let job = Job(kind: kind, title: title)
        jobs.insert(job, at: 0)
        let limiter = kind.isHeavy ? heavy : light
        job.task = Task { [weak job] in
            await limiter.acquire()
            defer { Task { await limiter.release() } }
            guard let job, !Task.isCancelled else { return }
            do {
                try MemoryGuard.check(kind)
                job.state = .running(progress: 0)
                let url = try await work { p in
                    Task { @MainActor in if case .running = job.state { job.state = .running(progress: p) } }
                }
                try Task.checkCancellation()
                job.state = .done(url)
            } catch is CancellationError {
                job.state = .cancelled
            } catch {
                job.state = .failed(error.localizedDescription)
            }
        }
        return job
    }

    func clearFinished() {
        jobs.removeAll {
            switch $0.state { case .done, .failed, .cancelled: true; default: false }
        }
    }
}

/// Vue réutilisable affichant l'état d'une tâche.
struct JobRow: View {
    @ObservedObject var job: Job
    @State private var rated = false

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                switch job.state {
                case .pending: Text("En attente…").font(.caption).foregroundStyle(.secondary)
                case .running(let p): ProgressView(value: p).tint(Theme.accent)
                case .done(let url):
                    HStack(spacing: 14) {
                        ShareLink(item: url) { Label("Partager", systemImage: "square.and.arrow.up") }.font(.caption)
                        if MotionLearner.shared.canRate(url) && !rated {
                            Button { MotionLearner.shared.feedback(for: url, liked: true); rated = true } label: { Text("👍") }
                                .frame(minWidth: 44, minHeight: 44)
                            Button { MotionLearner.shared.feedback(for: url, liked: false); rated = true } label: { Text("👎") }
                                .frame(minWidth: 44, minHeight: 44)
                        } else if rated {
                            Text("Merci, j'apprends ✨").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                case .failed(let msg): Text(msg).font(.caption).foregroundStyle(.red)
                case .cancelled: Text("Annulée").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if case .running = job.state {
                Button { job.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch job.state {
        case .done: Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        default: Image(systemName: "sparkles").foregroundStyle(Theme.accent)
        }
    }
}
