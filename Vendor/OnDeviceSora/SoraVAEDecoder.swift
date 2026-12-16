import Foundation
import CoreML

/// Décodeur VAE d'On-device Sora, réécrit pour charger les modèles depuis un dossier téléchargé
/// (l'original utilisait les classes générées par Xcode pour des modèles inclus dans l'app).
/// Même enchaînement et mêmes unités de calcul que l'original.
struct SoraVAEDecoder {
    let directory: URL

    private func run(_ name: String, _ input: MLMultiArray, _ units: MLComputeUnits) throws -> MLMultiArray {
        let config = MLModelConfiguration()
        config.computeUnits = units
        let model = try MLModel(contentsOf: directory.appending(path: "\(name).mlmodelc"), configuration: config)
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["latents": input]))
        guard let array = out.featureValue(for: "output")?.multiArrayValue else {
            throw DianaError.unsupported("Sortie manquante du modèle \(name)")
        }
        return array
    }

    func decode(latentVars: MLShapedArray<Float32>, progress: (Double) -> Void) async throws -> MLMultiArray {
        let cpu = MLComputeUnits.cpuOnly, gpu = MLComputeUnits.cpuAndGPU
        let temporalChunks = MLTensor(latentVars).split(count: 4, alongAxis: 2)
        var temporalDecoded: [MLMultiArray] = []
        for i in 0..<4 {
            var x = MLMultiArray(await temporalChunks[i].shapedArray(of: Float32.self))
            for (name, units) in [("vae_temporal_part1", cpu), ("vae_temporal_part2_1", cpu), ("vae_temporal_part2_2", gpu),
                                  ("vae_temporal_part2_3_1", cpu), ("vae_temporal_part2_3_2", cpu), ("vae_temporal_part2_3_3", cpu),
                                  ("vae_temporal_part2_3_4", cpu), ("vae_temporal_part2_4", cpu), ("vae_temporal_part3", cpu)] {
                try autoreleasepool { x = try run(name, x, units) }
            }
            temporalDecoded.append(x)
            progress(Double(i + 1) / 21)
        }
        let temporal = MLMultiArray(concatenating: temporalDecoded, axis: 2, dataType: .float32)
        let spatialChunks = MLTensor(MLShapedArray<Float32>(temporal)).split(count: 17, alongAxis: 2)
        var decoded: [MLMultiArray] = []
        for i in 0..<17 {
            var x = MLMultiArray(await spatialChunks[i].shapedArray(of: Float32.self))
            for (name, units) in [("vae_spatial_part1", gpu), ("vae_spatial_part2", gpu), ("vae_spatial_part3_1", gpu),
                                  ("vae_spatial_part3_2", gpu), ("vae_spatial_part3_3", cpu), ("vae_spatial_part3_4_1", cpu),
                                  ("vae_spatial_part3_4_2", cpu), ("vae_spatial_part3_4_3", cpu), ("vae_spatial_part4", gpu)] {
                try autoreleasepool { x = try run(name, x, units) }
            }
            decoded.append(x)
            progress(Double(5 + i) / 21)
        }
        return MLMultiArray(concatenating: decoded, axis: 2, dataType: .float32)
    }
}
