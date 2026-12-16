import XCTest
import SwiftUI
@testable import IAbyDiana

/// Phase 1 — socle : thème, file d'attente, mémoire, conformité.
@MainActor
final class Phase1_CoreTests: XCTestCase {

    func testThemeColorsMatchSpec() {
        let c = UIColor(Theme.accent)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 1, accuracy: 0.01)                 // #FF69B4
        XCTAssertEqual(g, 0x69 / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xB4 / 255.0, accuracy: 0.01)
        XCTAssertEqual(Theme.radius, 24)
    }

    func testHeavyJobsRunOneAtATime() async throws {
        let queue = JobQueue()
        let probe = ConcurrencyProbe()
        let jobs = (0..<3).map { i in
            queue.enqueue(kind: .image, title: "job \(i)") { _ in
                await probe.enter()
                try await Task.sleep(for: .milliseconds(150))
                await probe.leave()
                return URL(fileURLWithPath: "/tmp/\(i)")
            }
        }
        try await waitUntilFinished(jobs)
        let maxSeen = await probe.maxConcurrent
        XCTAssertEqual(maxSeen, 1, "Deux tâches lourdes ont tourné en même temps")
        for job in jobs { guard case .done = job.state else { return XCTFail("état \(job.state)") } }
    }

    func testFailedJobReportsError() async throws {
        let queue = JobQueue()
        let job = queue.enqueue(kind: .export, title: "échec") { _ in throw DianaError.noFaceFound }
        try await waitUntilFinished([job])
        guard case .failed(let msg) = job.state else { return XCTFail("attendu : échec") }
        XCTAssertTrue(msg.contains("visage"))
    }

    func testMemoryGuardDoesNotBlockLightTasks() {
        XCTAssertNoThrow(try MemoryGuard.check(.export))
    }

    func testProvenanceMetadataMentionsAI() {
        let items = Provenance.metadata(kind: "test", model: "unit")
        let text = items.compactMap { $0.value as? String }.joined(separator: " ")
        XCTAssertTrue(text.contains("Généré par IA"))
        XCTAssertTrue(text.contains("AI-generated"))
    }

    func testWatermarkIsDrawnInsideFrame() {
        let size = CGSize(width: 1080, height: 1920)
        let mark = Provenance.watermarkImage(for: size)
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(mark.extent), "filigrane hors cadre : \(mark.extent)")
        XCTAssertGreaterThan(mark.extent.width, 50)
    }

    func testAuditLogRecordsEntries() async {
        let before = await AuditLog.shared.entries().count
        await AuditLog.shared.record("unit-test", ["k": "v"])
        let after = await AuditLog.shared.entries().count
        XCTAssertEqual(after, before + 1)
    }

    // MARK: utilitaires

    private func waitUntilFinished(_ jobs: [Job], timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let finished = jobs.allSatisfy {
                switch $0.state { case .done, .failed, .cancelled: true; default: false }
            }
            if finished { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("délai dépassé")
    }
}

actor ConcurrencyProbe {
    private var current = 0
    private(set) var maxConcurrent = 0
    func enter() { current += 1; maxConcurrent = max(maxConcurrent, current) }
    func leave() { current -= 1 }
}
