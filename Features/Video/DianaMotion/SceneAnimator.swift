import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Vision

/// Une scène prête à animer : décor, sujet détouré et particules.
/// Le sujet (personne, animal, objet principal) est séparé par Vision ; le trou laissé dans le décor est
/// comblé par une version floutée de l'image, pour que le décalage de profondeur (parallaxe) reste propre.
final class SceneAnimator: @unchecked Sendable {
    let plan: ScenePlan
    let size: CGSize
    private let background: CIImage
    private let subject: CIImage?
    private let subjectCenter: CGPoint
    private let noise: CIImage
    private let particles: ParticleField
    private let params: MotionParams

    init(image: CGImage, plan: ScenePlan, size: CGSize, params: MotionParams) {
        self.plan = plan
        self.size = size
        self.params = params
        // Image agrandie (Lanczos) avec une marge pour les mouvements de caméra.
        let side = max(size.width, size.height) * 1.25
        let base = CIImage(cgImage: image).aspectFill(CGSize(width: side, height: side))
        let mask = Self.subjectMask(for: image, side: side)
        if let mask {
            let dilated = mask.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: side * 0.02])
                .applyingGaussianBlur(sigma: Double(side) * 0.01).cropped(to: base.extent)
            let filler = base.clampedToExtent().applyingGaussianBlur(sigma: Double(side) * 0.04).cropped(to: base.extent)
            let hole = CIFilter.blendWithMask()
            hole.inputImage = filler; hole.backgroundImage = base; hole.maskImage = dilated
            background = hole.outputImage ?? base
            let cut = CIFilter.blendWithMask()
            cut.inputImage = base
            cut.backgroundImage = CIImage(color: .clear).cropped(to: base.extent)
            cut.maskImage = mask.applyingGaussianBlur(sigma: 1.5).cropped(to: base.extent)
            subject = cut.outputImage
            subjectCenter = Self.centroid(of: mask, side: side)
        } else {
            background = base
            subject = nil
            subjectCenter = CGPoint(x: side / 2, y: side / 2)
        }
        // Bruit lissé : sert à faire onduler le décor (vent, eau, feuillage).
        noise = (CIFilter.randomGenerator().outputImage ?? CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)))
            .transformed(by: CGAffineTransform(scaleX: 24, y: 24))
            .applyingGaussianBlur(sigma: 18)
        particles = ParticleField(effects: plan.effects, density: params.particles, size: size, seed: plan.seed)
    }

    /// Image de la scène à l'instant `time` (secondes depuis le début de la scène).
    func frame(at time: Double) -> CIImage {
        let side = max(size.width, size.height) * 1.25
        let u = min(1, max(0, time / max(plan.duration, 0.01)))
        let e = u * u * (3 - 2 * u)
        let amount = 0.35 + 0.9 * params.camera

        // 1. Caméra : la même trajectoire pour décor et sujet, mais le sujet bouge plus (il est plus proche).
        var zoom = 1.0, dx = 0.0, dy = 0.0
        switch plan.camera {
        case .pushIn: zoom = 1 + 0.18 * amount * e
        case .pullOut: zoom = 1 + 0.18 * amount * (1 - e)
        case .orbitLeft: dx = -0.06 * amount * (e - 0.5); zoom = 1.06
        case .orbitRight: dx = 0.06 * amount * (e - 0.5); zoom = 1.06
        case .craneUp: dy = 0.05 * amount * (e - 0.5); zoom = 1.05 + 0.04 * amount * e
        case .drift: dx = 0.03 * amount * sin(time * 0.7); dy = 0.02 * amount * cos(time * 0.5); zoom = 1.04
        }

        // 2. Décor animé : ondulation douce par carte de déplacement en mouvement.
        var bg = background.clampedToExtent()
        let wind = plan.effects.contains(.wind) || plan.effects.contains(.rain) ? 1.4 : 1.0
        let ambientScale = (2 + 10 * params.ambient) * wind
        let movingNoise = noise.transformed(by: CGAffineTransform(translationX: CGFloat(time * 22 * wind), y: CGFloat(time * 9)))
        let displace = CIFilter.displacementDistortion()
        displace.inputImage = bg
        displace.displacementImage = movingNoise
        displace.scale = Float(ambientScale)
        bg = (displace.outputImage ?? bg)
        bg = place(bg, zoom: zoom, dx: dx, dy: dy, depth: 1, side: side)

        // 3. Sujet : parallaxe plus forte + respiration et léger balancement.
        var out = bg
        if let subject {
            let life = 0.3 + 1.2 * params.subject
            let breathe = 1 + 0.012 * life * sin(time * 2 * .pi / 3.1)
            let sway = 0.012 * life * sin(time * 2 * .pi / 4.3 + 0.7)        // radians
            let bob = Double(side) * 0.004 * life * sin(time * 2 * .pi / 2.6)
            let c = subjectCenter
            let local = CGAffineTransform(translationX: -c.x, y: -c.y)
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(sway)))
                .concatenating(CGAffineTransform(scaleX: CGFloat(breathe), y: CGFloat(breathe)))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y + CGFloat(bob)))
            let moved = place(subject.transformed(by: local), zoom: zoom, dx: dx, dy: dy, depth: 1.6, side: side)
            out = moved.composited(over: bg)
        }
        out = out.cropped(to: CGRect(origin: .zero, size: size))

        // 4. Lumière : rayons de soleil, halo qui respire.
        if plan.effects.contains(.sunbeams) || params.light > 0.6 {
            let sun = CIFilter.sunbeamsGenerator()
            sun.center = CGPoint(x: size.width * (0.8 - 0.1 * CGFloat(e)), y: size.height * 0.88)
            sun.color = CIColor(red: 1, green: 0.85, blue: 0.7, alpha: 1)
            sun.sunRadius = Float(size.width * 0.05)
            sun.maxStriationRadius = 2.6
            sun.striationStrength = 0.5
            sun.striationContrast = 1.4
            sun.time = Float(time * 0.15)
            if let beams = sun.outputImage?.cropped(to: out.extent) {
                let alpha = 0.18 + 0.35 * params.light
                let faded = beams.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
                out = faded.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: out])
            }
        }
        if plan.effects.contains(.mist) {
            let mist = noise.transformed(by: CGAffineTransform(translationX: CGFloat(time * 14), y: 0))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0.35, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)])
                .cropped(to: out.extent)
            out = mist.composited(over: out)
        }

        // 5. Particules (pluie, neige, étincelles, braises, bokeh).
        if let layer = particles.render(at: time) { out = CIImage(cgImage: layer).composited(over: out) }

        // 6. Étalonnage : contraste, saturation, vignette.
        let g = params.grade
        out = out.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1 + 0.25 * g, kCIInputContrastKey: 1 + 0.08 * g, kCIInputBrightnessKey: 0.0])
        out = out.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: 0.3 + 0.6 * g, kCIInputRadiusKey: 1.6])
        return out.cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Place une couche dans le cadre de sortie : zoom et déplacement de caméra, amplifiés selon la profondeur.
    private func place(_ image: CIImage, zoom: Double, dx: Double, dy: Double, depth: Double, side: CGFloat) -> CIImage {
        let z = 1 + (zoom - 1) * depth
        let scale = CGFloat(z) * size.width / side
        let cx = side / 2 + CGFloat(dx * depth) * side, cy = side / 2 + CGFloat(dy * depth) * side
        return image
            .transformed(by: CGAffineTransform(translationX: -cx, y: -cy))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
    }

    /// Masque du sujet principal (Vision, iOS 17+). nil si rien n'est détecté ou si l'appareil ne le permet pas.
    static func subjectMask(for image: CGImage, side: CGFloat) -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty else { return nil }
            let buffer = try result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
            let mask = CIImage(cvPixelBuffer: buffer)
            // Même cadrage que l'image (aspectFill sur un carré de côté `side`).
            return mask.aspectFill(CGSize(width: side, height: side))
        } catch {
            return nil
        }
    }

    /// Centre de masse approximatif du sujet (échantillonné sur une grille).
    static func centroid(of mask: CIImage, side: CGFloat) -> CGPoint {
        let n = 32
        var data = [Float](repeating: 0, count: n * n)
        let small = mask.transformed(by: CGAffineTransform(scaleX: CGFloat(n) / side, y: CGFloat(n) / side))
        sharedCIContext.render(small, toBitmap: &data, rowBytes: n * 4,
                               bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .Rf, colorSpace: nil)
        var sx = 0.0, sy = 0.0, sw = 0.0
        for y in 0..<n {
            for x in 0..<n {
                let w = Double(data[y * n + x])
                sx += w * Double(x); sy += w * Double(n - 1 - y); sw += w
            }
        }
        guard sw > 0 else { return CGPoint(x: side / 2, y: side / 2) }
        return CGPoint(x: CGFloat(sx / sw + 0.5) * side / CGFloat(n), y: CGFloat(sy / sw + 0.5) * side / CGFloat(n))
    }
}

/// Système de particules déterministe, dessiné avec Core Graphics.
struct ParticleField: Sendable {
    private struct Particle: Sendable {
        var x, y, speed, size, phase, drift: Double
        var kind: AmbientEffect
    }

    private let particles: [Particle]
    private let size: CGSize

    init(effects: Set<AmbientEffect>, density: Double, size: CGSize, seed: UInt64) {
        self.size = size
        var rng = SeededGenerator(seed: seed)
        var list: [Particle] = []
        let factor = 0.4 + 1.2 * density
        let counts: [AmbientEffect: Int] = [.rain: 260, .snow: 140, .sparkles: 70, .embers: 60, .bokeh: 24]
        for effect in effects {
            guard let base = counts[effect] else { continue }
            for _ in 0..<Int(Double(base) * factor) {
                list.append(Particle(x: .random(in: 0...1, using: &rng), y: .random(in: 0...1, using: &rng),
                                     speed: .random(in: 0.6...1.4, using: &rng), size: .random(in: 0.5...1.5, using: &rng),
                                     phase: .random(in: 0...(2 * .pi), using: &rng), drift: .random(in: -1...1, using: &rng),
                                     kind: effect))
            }
        }
        particles = list
    }

    func render(at t: Double) -> CGImage? {
        guard !particles.isEmpty else { return nil }
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let W = Double(w), H = Double(h)
        func wrap(_ v: Double) -> Double { v - floor(v) }
        for p in particles {
            switch p.kind {
            case .rain:
                let y = wrap(p.y - t * 1.6 * p.speed) * H, x = wrap(p.x + t * 0.08) * W
                ctx.setStrokeColor(CGColor(red: 0.85, green: 0.9, blue: 1, alpha: 0.35))
                ctx.setLineWidth(1.2 * p.size)
                ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x - 4, y: y + 26 * p.speed))
                ctx.strokePath()
            case .snow:
                let y = wrap(p.y - t * 0.12 * p.speed) * H
                let x = wrap(p.x + 0.02 * sin(t * 1.3 + p.phase) + 0.01 * p.drift * t) * W
                let r = 2.2 * p.size
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            case .sparkles:
                let twinkle = max(0, sin(t * 3 * p.speed + p.phase))
                let x = wrap(p.x + 0.01 * sin(t + p.phase)) * W, y = wrap(p.y + t * 0.03 * p.speed) * H
                let r = 3.5 * p.size * twinkle
                guard r > 0.3 else { continue }
                ctx.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.97, alpha: 0.9 * twinkle))
                ctx.fillEllipse(in: CGRect(x: x - r / 2, y: y - r / 2, width: r, height: r))
                ctx.setStrokeColor(CGColor(red: 1, green: 0.95, blue: 1, alpha: 0.6 * twinkle))
                ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: x - 2.5 * r, y: y)); ctx.addLine(to: CGPoint(x: x + 2.5 * r, y: y))
                ctx.move(to: CGPoint(x: x, y: y - 2.5 * r)); ctx.addLine(to: CGPoint(x: x, y: y + 2.5 * r))
                ctx.strokePath()
            case .embers:
                let y = wrap(p.y + t * 0.18 * p.speed) * H
                let x = wrap(p.x + 0.03 * sin(t * 2 + p.phase)) * W
                let glow = 0.5 + 0.5 * sin(t * 6 + p.phase)
                let r = 2.5 * p.size
                ctx.setFillColor(CGColor(red: 1, green: 0.55 + 0.25 * glow, blue: 0.15, alpha: 0.5 + 0.4 * glow))
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            case .bokeh:
                let x = wrap(p.x + 0.01 * t * p.drift) * W, y = p.y * H
                let r = (18 + 22 * p.size) * (0.9 + 0.1 * sin(t + p.phase))
                ctx.setFillColor(CGColor(red: 1, green: 0.75 + 0.2 * p.drift, blue: 0.85, alpha: 0.12))
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            default:
                continue
            }
        }
        return ctx.makeImage()
    }
}

/// Générateur pseudo-aléatoire reproductible (SplitMix64).
struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
