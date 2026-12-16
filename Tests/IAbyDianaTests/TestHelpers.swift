import XCTest
import AVFoundation
import CoreGraphics
@testable import IAbyDiana

enum TestMedia {
    /// Image unie (ou en dégradé) de taille donnée.
    static func image(width: Int = 512, height: Int = 512, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 1 - red, green: 1 - green, blue: 1 - blue, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return ctx.makeImage()!
    }

    /// Petite vidéo synthétique (sans audio).
    static func video(seconds: Int = 1, fps: Int32 = 15, width: Int = 320, height: Int = 240) async throws -> URL {
        let frames = (0..<(seconds * Int(fps))).map { i in
            image(width: width, height: height, red: CGFloat(i % 10) / 10, green: 0.4, blue: 0.7)
        }
        let url = WorkDir.temp("mp4")
        try await FrameSequenceWriter.write(frames: frames, fps: fps, to: url)
        return url
    }

    /// Son sinusoïdal (WAV).
    static func tone(seconds: Double = 1, sampleRate: Int = 16_000) throws -> URL {
        let n = Int(seconds * Double(sampleRate))
        let samples = (0..<n).map { Float(sin(Double($0) * 2 * .pi * 440 / Double(sampleRate)) * 0.3) }
        return try writeWAV(samples: samples, sampleRate: sampleRate)
    }

    static func duration(_ url: URL) async throws -> Double {
        try await AVURLAsset(url: url).load(.duration).seconds
    }

    static func videoSize(_ url: URL) async throws -> CGSize? {
        guard let t = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { return nil }
        let (size, transform) = try await t.load(.naturalSize, .preferredTransform)
        let r = size.applying(transform)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }

    static func hasAudio(_ url: URL) async throws -> Bool {
        !(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)).isEmpty
    }
}
