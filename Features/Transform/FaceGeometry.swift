import CoreGraphics
import CoreImage
import Vision

/// Outils géométriques partagés par les deux moteurs de face swap.
/// Toutes les coordonnées sont en pixels, origine en bas à gauche (repère commun Vision / CoreImage / CGContext).
enum FaceGeometry {

    struct Landmarks {
        var five: [CGPoint]        // œil gauche, œil droit (à l'écran), nez, coin gauche, coin droit de la bouche
        var hull: [CGPoint]        // contour du visage (mâchoire + sourcils), enveloppe convexe
        var lips: [CGPoint]
        var box: CGRect
    }

    static func detect(in image: CIImage) throws -> [Landmarks] {
        let req = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        let size = image.extent.size
        return (req.results ?? []).compactMap { landmarks(of: $0, size: size) }
    }

    static func largest(in image: CIImage) throws -> Landmarks? {
        try detect(in: image).max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    }

    static func landmarks(of face: VNFaceObservation, size: CGSize) -> Landmarks? {
        guard let lm = face.landmarks,
              let le = lm.leftEye?.pointsInImage(imageSize: size), !le.isEmpty,
              let re = lm.rightEye?.pointsInImage(imageSize: size), !re.isEmpty,
              let lips = lm.outerLips?.pointsInImage(imageSize: size), lips.count > 2,
              let contour = lm.faceContour?.pointsInImage(imageSize: size), contour.count > 2
        else { return nil }
        let nose = lm.noseCrest?.pointsInImage(imageSize: size).last
            ?? lm.nose?.pointsInImage(imageSize: size).first
            ?? centroid(lips)
        let eyes = [centroid(le), centroid(re)].sorted { $0.x < $1.x }
        guard let mouthL = lips.min(by: { $0.x < $1.x }), let mouthR = lips.max(by: { $0.x < $1.x }) else { return nil }
        let brows = (lm.leftEyebrow?.pointsInImage(imageSize: size) ?? []) + (lm.rightEyebrow?.pointsInImage(imageSize: size) ?? [])
        let b = face.boundingBox
        return Landmarks(five: [eyes[0], eyes[1], nose, mouthL, mouthR],
                         hull: convexHull(contour + brows),
                         lips: lips,
                         box: CGRect(x: b.minX * size.width, y: b.minY * size.height, width: b.width * size.width, height: b.height * size.height))
    }

    static func centroid(_ pts: [CGPoint]) -> CGPoint {
        CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count), y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }

    /// Similitude (rotation + échelle uniforme + translation) par moindres carrés, src → dst.
    static func similarity(from src: [CGPoint], to dst: [CGPoint]) -> CGAffineTransform {
        let n = CGFloat(src.count)
        let ms = CGPoint(x: src.map(\.x).reduce(0, +) / n, y: src.map(\.y).reduce(0, +) / n)
        let md = CGPoint(x: dst.map(\.x).reduce(0, +) / n, y: dst.map(\.y).reduce(0, +) / n)
        var num1: CGFloat = 0, num2: CGFloat = 0, den: CGFloat = 0
        for (s, d) in zip(src, dst) {
            let sx = s.x - ms.x, sy = s.y - ms.y, dx = d.x - md.x, dy = d.y - md.y
            num1 += sx * dx + sy * dy; num2 += sx * dy - sy * dx; den += sx * sx + sy * sy
        }
        guard den > 0 else { return .identity }
        let a = num1 / den, b = num2 / den
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: md.x - (a * ms.x - b * ms.y), ty: md.y - (b * ms.x + a * ms.y))
    }

    /// Gabarit ArcFace (insightface face_align.estimate_norm), converti en origine bas-gauche.
    static func arcfaceTemplate(size: Int) -> [CGPoint] {
        let base: [(CGFloat, CGFloat)] = [(38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041)]
        let ratio: CGFloat, dx: CGFloat
        if size % 112 == 0 { ratio = CGFloat(size) / 112; dx = 0 } else { ratio = CGFloat(size) / 128; dx = 8 * ratio }
        return base.map { CGPoint(x: $0.0 * ratio + dx, y: CGFloat(size) - $0.1 * ratio) }
    }

    /// Masque en niveaux de gris : polygone blanc sur fond noir, de la taille du canevas.
    static func polygonMask(_ pts: [CGPoint], canvas: CGSize) -> CIImage {
        let w = max(1, Int(canvas.width)), h = max(1, Int(canvas.height))
        guard pts.count > 2,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: canvas)) }
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.addLines(between: pts); ctx.closePath(); ctx.fillPath()
        return ctx.makeImage().map { CIImage(cgImage: $0) } ?? CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: canvas))
    }

    /// Enveloppe convexe (algorithme de la chaîne monotone d'Andrew).
    static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
        let pts = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard pts.count > 2 else { return pts }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    /// Couleur moyenne d'une zone (RGB 0…1).
    static func averageColor(of image: CIImage, in rect: CGRect) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let r = rect.intersection(image.extent)
        guard !r.isNull, r.width > 1, r.height > 1,
              let out = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: r)])?.outputImage
        else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        sharedCIContext.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return (CGFloat(px[0]) / 255, CGFloat(px[1]) / 255, CGFloat(px[2]) / 255)
    }
}
