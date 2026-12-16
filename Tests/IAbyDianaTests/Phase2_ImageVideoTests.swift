import XCTest
import AVFoundation
import ImageIO
@testable import IAbyDiana

/// Phase 2 — génération d'images et de vidéos.
/// Les tests « modèle » sont ignorés (XCTSkip) tant que Mobile-O n'est pas téléchargé dans l'app.
final class Phase2_ImageVideoTests: XCTestCase {

    func testKenBurnsRendersPlayableVideo() async throws {
        let frames = [TestMedia.image(red: 1, green: 0.4, blue: 0.7), TestMedia.image(red: 0.7, green: 0.7, blue: 0.7)]
        let url = try await KenBurnsRenderer.render(keyframes: frames, totalSeconds: 3, size: CGSize(width: 512, height: 512),
                                                    fps: 30, watermark: true) { _ in }
        let d = try await TestMedia.duration(url)
        XCTAssertEqual(d, 3, accuracy: 0.15)
        let size = try await TestMedia.videoSize(url)
        XCTAssertEqual(size, CGSize(width: 512, height: 512))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testAnimatedEngineMakesOneShotPerLine() async throws {
        let fake = CountingImageEngine()
        let req = VideoRequest(prompt: "une plage\nune forêt\nune ville", style: .anime, seconds: 3, startImage: nil)
        let engine = AnimatedVideoEngine(images: fake, outputSize: CGSize(width: 256, height: 256), fps: 15)
        let url = try await engine.generate(req, watermark: false) { _ in }
        let calls = await fake.count
        XCTAssertEqual(calls, 3)
        let d = try await TestMedia.duration(url)
        XCTAssertEqual(d, 3, accuracy: 0.2)
    }

    func testSavedImageCarriesAIDescription() throws {
        let url = try saveGenerated(TestMedia.image(red: 1, green: 0, blue: 0.5), style: .manga, watermark: true)
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let png = props?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        let desc = png?[kCGImagePropertyPNGDescription] as? String
        XCTAssertEqual(desc?.contains("Généré par IA"), true)
    }

    /// Critère : une image 512×512 générée par Mobile-O en moins de 30 s (chargement inclus, hors premier téléchargement).
    @MainActor
    func testMobileOGeneratesImage() async throws {
        try XCTSkipUnless(MobileOService.shared.modelsReady, "Mobile-O non téléchargé : Réglages › Modèles dans l'app")
        let start = Date()
        let image = try await MobileOService.shared.generate(prompt: "a pink flower, photorealistic", steps: 15, seed: 42)
        XCTAssertEqual(image.width, 512)
        XCTAssertEqual(image.height, 512)
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }
}

/// Moteur d'image factice : renvoie une couleur différente à chaque appel.
actor CountingImageEngine: ImageGenerating {
    private(set) var count = 0
    func generate(prompt: String, style: VisualStyle, seed: UInt64?) async throws -> CGImage {
        count += 1
        return TestMedia.image(red: CGFloat(count) / 4, green: 0.5, blue: 0.8)
    }
}
