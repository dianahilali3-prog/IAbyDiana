import XCTest
import AVFoundation
import CoreImage
@testable import IAbyDiana

/// Phase 3 — transformation vidéo (géométrie du visage, décor, voix, montage).
final class Phase3_TransformTests: XCTestCase {

    func testSimilarityRecoversKnownTransform() {
        let src = [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 12), CGPoint(x: 30, y: 30), CGPoint(x: 15, y: 50), CGPoint(x: 45, y: 52)]
        let truth = CGAffineTransform(rotationAngle: 0.3).scaledBy(x: 1.7, y: 1.7).translatedBy(x: 20, y: -5)
        let dst = src.map { $0.applying(truth) }
        let est = FaceGeometry.similarity(from: src, to: dst)
        for (s, d) in zip(src, dst) {
            let p = s.applying(est)
            XCTAssertEqual(p.x, d.x, accuracy: 0.01)
            XCTAssertEqual(p.y, d.y, accuracy: 0.01)
        }
    }

    func testConvexHull() {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10), CGPoint(x: 5, y: 5)]
        let hull = FaceGeometry.convexHull(pts)
        XCTAssertEqual(hull.count, 4)
        XCTAssertFalse(hull.contains(CGPoint(x: 5, y: 5)))
    }

    func testArcfaceTemplateFitsCrop() {
        for size in [112, 128, 512] {
            for p in FaceGeometry.arcfaceTemplate(size: size) {
                XCTAssertTrue((0...CGFloat(size)).contains(p.x) && (0...CGFloat(size)).contains(p.y))
            }
        }
    }

    func testGeometricSwapRejectsImageWithoutFace() async throws {
        let video = try await TestMedia.video(seconds: 1)
        do {
            _ = try await GeometricFaceSwap().swapVideo(input: video, sourceFace: TestMedia.image(red: 0, green: 0, blue: 1),
                                                        watermark: false, progress: nil)
            XCTFail("aurait dû échouer : aucun visage")
        } catch DianaError.noFaceFound {
            // attendu
        }
    }

    func testMattingProducesVideoOfSameDuration() async throws {
        let video = try await TestMedia.video(seconds: 1)
        let out = try await MattingEngine().composite(video: video, background: .image(BackgroundPreset.rosePastel.image), watermark: true)
        let a = try await TestMedia.duration(video), b = try await TestMedia.duration(out)
        XCTAssertEqual(a, b, accuracy: 0.1)
    }

    func testSystemVoiceSynthesizesFrench() async throws {
        let voices = VoiceCatalog.voices(for: "fr").filter { $0.engine == .system }
        let voice = try XCTUnwrap(voices.first, "aucune voix française installée sur l'appareil")
        let url = try await VoiceCatalog.synthesize(text: "Bonjour Diana", voice: voice)
        let d = try await TestMedia.duration(url)
        XCTAssertGreaterThan(d, 0.3)
    }

    func testArabicOffersSystemVoicesOnly() {
        let voices = VoiceCatalog.voices(for: "ar")
        XCTAssertTrue(voices.allSatisfy { $0.engine == .system }, "Qwen3-TTS ne gère pas l'arabe")
    }

    func testConsentIsEnforcedByPipeline() async throws {
        let video = try await TestMedia.video(seconds: 1)
        let pipeline = TransformPipeline(editor: VideoEditor(), images: CountingImageEngine(), server: nil, watermark: false)
        var options = TransformOptions()
        options.referenceFace = TestMedia.image(red: 1, green: 1, blue: 1)
        do {
            _ = try await pipeline.run(video: video, options: options) { _ in }
            XCTFail("la transformation aurait dû exiger le consentement")
        } catch DianaError.consentMissing {
            // attendu
        }
    }

    func testMontageConcatenatesAndReplacesAudio() async throws {
        let a = try await TestMedia.video(seconds: 1), b = try await TestMedia.video(seconds: 2)
        let editor = VideoEditor()
        let joined = try await editor.concatenate([a, b], watermark: true)
        let d = try await TestMedia.duration(joined)
        XCTAssertEqual(d, 3, accuracy: 0.15)

        let withVoice = try await editor.replaceAudio(video: joined, audio: try TestMedia.tone(seconds: 2))
        let hasAudio = try await TestMedia.hasAudio(withVoice)
        XCTAssertTrue(hasAudio)
    }

    func testTrimKeepsSelectedRange() async throws {
        let v = try await TestMedia.video(seconds: 2)
        var clip = Clip(url: v)
        clip.start = CMTime(seconds: 0.5, preferredTimescale: 600)
        clip.end = CMTime(seconds: 1.5, preferredTimescale: 600)
        let editor = VideoEditor()
        let out = try await editor.export(editor.build(clips: [clip]), watermark: false)
        let d = try await TestMedia.duration(out)
        XCTAssertEqual(d, 1, accuracy: 0.15)
    }
}
