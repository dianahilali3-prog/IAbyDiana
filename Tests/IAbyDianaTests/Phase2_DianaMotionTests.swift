import XCTest
import AVFoundation
import CoreGraphics
@testable import IAbyDiana

final class Phase2_DianaMotionTests: XCTestCase {

    func testPlannerRespectsDurationAndSplitsScenes() {
        let long = MotionPlanner.plan(prompt: "un chat sous la pluie", seconds: 12)
        XCTAssertGreaterThanOrEqual(long.count, 3)
        XCTAssertEqual(long.reduce(0) { $0 + $1.duration }, 12, accuracy: 0.001)
        XCTAssertTrue(long[0].effects.contains(.rain))

        let lines = MotionPlanner.plan(prompt: "une plage\nune forêt enneigée", seconds: 8)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].effects.contains(.snow))

        let clamped = MotionPlanner.plan(prompt: "x", seconds: 60)
        XCTAssertEqual(clamped.reduce(0) { $0 + $1.duration }, 15, accuracy: 0.001)
        XCTAssertEqual(MotionPlanner.effects(for: "rien de spécial"), [.wind])
    }

    func testLearnerMovesTowardLikedSettings() throws {
        let suite = "dianaMotionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let learner = MotionLearner(defaults: defaults)
        let before = learner.current
        var tried = before
        tried.camera = 1; tried.particles = 1
        let video = URL(fileURLWithPath: "/tmp/test-\(UUID().uuidString).mp4")
        learner.register(tried, for: video)
        XCTAssertTrue(learner.canRate(video))
        learner.feedback(for: video, liked: true)
        XCTAssertFalse(learner.canRate(video))
        XCTAssertGreaterThan(learner.current.camera, before.camera)
        XCTAssertEqual(learner.ratingsCount, 1)

        // Persisté : un nouveau learner relit le même état.
        let reloaded = MotionLearner(defaults: defaults)
        XCTAssertEqual(reloaded.current, learner.current)

        var rng = SeededGenerator(seed: 3)
        let s = learner.sample(using: &rng)
        XCTAssertEqual(s, s.clamped())
    }

    func testParticleFieldRenders() {
        let field = ParticleField(effects: [.snow, .sparkles], density: 0.8, size: CGSize(width: 256, height: 256), seed: 7)
        let img = field.render(at: 1.5)
        XCTAssertNotNil(img)
        XCTAssertEqual(img?.width, 256)
    }

    func testDianaMotionProducesLongVideo() async throws {
        let suite = "dianaMotionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fake = CountingImageEngine()
        var engine = DianaMotionEngine(images: fake)
        engine.size = CGSize(width: 384, height: 384)   // plus petit pour le simulateur
        engine.fps = 15
        engine.learner = MotionLearner(defaults: defaults)

        let req = VideoRequest(prompt: "une forêt magique avec des lucioles", style: .anime, seconds: 12, startImage: nil)
        let url = try await engine.generate(req) { _ in }
        let calls = await fake.count
        XCTAssertGreaterThanOrEqual(calls, 3)
        let d = try await TestMedia.duration(url)
        XCTAssertEqual(d, 12, accuracy: 0.3)
        let size = try await TestMedia.videoSize(url)
        XCTAssertEqual(size?.width, 384)
        XCTAssertTrue(engine.learner.canRate(url))
    }
}
