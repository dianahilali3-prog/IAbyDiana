// swift-tools-version: 6.2
// Copie locale de WhisperKit + TTSKit (argmaxinc/WhisperKit, tag v1.1.1, licence MIT : voir LICENSE).
// Pourquoi une copie : le manifeste d'origine pour Swift 6.2 exige swift-argument-parser ≥ 1.7 (pour son
// outil en ligne de commande), alors que swift-transformers 0.1.24, imposé par Mobile-O, exige 1.4.x.
// Ici, seules les bibliothèques utilisées par l'app sont gardées : plus aucune dépendance externe.
// Sources non modifiées ; réglages identiques au manifeste d'origine (sans library evolution).
import PackageDescription

let settings: [SwiftSetting] = [
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "ArgmaxOSS",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "WhisperKit", targets: ["WhisperKit"]),
        .library(name: "TTSKit", targets: ["TTSKit"]),
    ],
    targets: [
        .target(name: "ArgmaxCore", swiftSettings: settings),
        .target(name: "WhisperKit", dependencies: ["ArgmaxCore"], swiftSettings: settings),
        .target(name: "TTSKit", dependencies: ["ArgmaxCore"], swiftSettings: settings),
    ],
    swiftLanguageModes: [.v6]
)
