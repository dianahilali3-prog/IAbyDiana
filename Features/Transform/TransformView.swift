import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import AVKit

struct TransformView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var queue: JobQueue

    @State private var videoItem: PhotosPickerItem?
    @State private var video: URL?
    @State private var player: AVPlayer?

    @State private var swapFace = false
    @State private var faceItem: PhotosPickerItem?
    @State private var faceImage: UIImage?

    enum BackgroundMode: String, CaseIterable, Identifiable { case image = "Image", preset = "Banque", ai = "Généré par IA"; var id: Self { self } }
    @State private var changeBackground = false
    @State private var bgMode: BackgroundMode = .preset
    @State private var bgItem: PhotosPickerItem?
    @State private var bgImage: UIImage?
    @State private var preset: BackgroundPreset = .rosePastel
    @State private var bgPrompt = ""

    @State private var changeVoice = false
    @State private var language = "fr"
    @State private var voice: VoiceOption?
    @State private var useClone = false
    @State private var cloneReference: URL?
    @State private var showRefImporter = false

    @State private var showConsent = false
    @AppStorage("imageEngine") private var imageEngineRaw = ImageEngineKind.mobileO.rawValue

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    Text("1. Ta vidéo").font(.headline)
                    PhotosPicker(selection: $videoItem, matching: .videos) {
                        Label(video == nil ? "Importer une vidéo" : "Changer de vidéo", systemImage: "video.badge.plus")
                    }
                    if let player { VideoPlayer(player: player).frame(height: 200).clipShape(RoundedRectangle(cornerRadius: 16)) }
                }

                Card {
                    Toggle("Remplacer le visage", isOn: $swapFace).font(.headline)
                    if swapFace {
                        PhotosPicker(selection: $faceItem, matching: .images) {
                            Label(faceImage == nil ? "Visage de référence" : "Changer le visage", systemImage: "face.smiling")
                        }
                        if let faceImage { Image(uiImage: faceImage).resizable().scaledToFill().frame(width: 80, height: 80).clipShape(Circle()) }
                        Text("Moteur : \(ModelStore.isInstalled("faceswap") ? "IA (inswapper 128)" : "géométrique, sans modèle"). Fonctionne au mieux avec une vidéo de face, bien éclairée, et une photo de référence nette et de face.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }

                Card {
                    Toggle("Changer le décor", isOn: $changeBackground).font(.headline)
                    if changeBackground {
                        Picker("Source", selection: $bgMode) { ForEach(BackgroundMode.allCases) { Text($0.rawValue).tag($0) } }
                            .pickerStyle(.segmented)
                        switch bgMode {
                        case .image:
                            PhotosPicker(selection: $bgItem, matching: .images) { Label("Choisir une image de fond", systemImage: "photo") }
                            if let bgImage { Image(uiImage: bgImage).resizable().scaledToFit().frame(height: 100) }
                        case .preset:
                            Picker("Décor", selection: $preset) { ForEach(BackgroundPreset.allCases) { Text($0.rawValue).tag($0) } }
                        case .ai:
                            TextField("Ex. : une plage au coucher du soleil", text: $bgPrompt).textFieldStyle(.roundedBorder)
                            Text("L'image de fond est générée sur l'iPhone (moteur choisi dans l'onglet Images).")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }

                Card {
                    Toggle("Transformer la voix", isOn: $changeVoice).font(.headline)
                    if changeVoice {
                        Picker("Langue", selection: $language) {
                            Text("Français").tag("fr"); Text("العربية").tag("ar"); Text("English").tag("en")
                        }.pickerStyle(.segmented)
                        if env.serverClient != nil {
                            Toggle("Cloner une voix de référence (serveur)", isOn: $useClone)
                        }
                        if useClone && env.serverClient != nil {
                            Button(cloneReference?.lastPathComponent ?? "Choisir un extrait audio (10–20 s)") { showRefImporter = true }
                        } else {
                            Picker("Voix", selection: $voice) {
                                Text("—").tag(VoiceOption?.none)
                                ForEach(VoiceCatalog.voices(for: language)) { Text($0.label).tag(Optional($0)) }
                            }
                            if language == "ar" {
                                Text("Arabe : voix système iOS (les voix IA locales ne gèrent pas encore l'arabe). Pour une meilleure qualité, téléchargez une voix arabe « améliorée » dans Réglages iOS › Accessibilité › Contenu énoncé.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Text("Le texte est transcrit (Whisper) puis relu par la nouvelle voix : le rythme peut différer de la vidéo.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }

                Button("Lancer la transformation") { start() }
                    .buttonStyle(PinkButtonStyle())
                    .disabled(!canStart)

                Card {
                    Text("Transformations").font(.headline)
                    ForEach(queue.jobs.filter { $0.kind == .transform }) { JobRow(job: $0) }
                }
            }
            .padding()
        }
        .navigationTitle("Transformation")
        .girlyBackground()
        .sheet(isPresented: $showConsent) {
            ConsentSheet(involvesFace: swapFace, involvesVoice: changeVoice) { enqueue(consent: true) }
        }
        .fileImporter(isPresented: $showRefImporter, allowedContentTypes: [.audio]) { r in
            if case .success(let url) = r, url.startAccessingSecurityScopedResource() {
                let dest = WorkDir.temp(url.pathExtension); try? FileManager.default.copyItem(at: url, to: dest)
                url.stopAccessingSecurityScopedResource(); cloneReference = dest
            }
        }
        .onChange(of: language) { _, _ in voice = nil }
        .onChange(of: videoItem) { _, i in
            Task {
                video = try? await i?.loadTransferable(type: MovieFile.self)?.url
                player = video.map { AVPlayer(url: $0) }
            }
        }
        .onChange(of: faceItem) { _, i in Task { if let d = try? await i?.loadTransferable(type: Data.self) { faceImage = UIImage(data: d) } } }
        .onChange(of: bgItem) { _, i in Task { if let d = try? await i?.loadTransferable(type: Data.self) { bgImage = UIImage(data: d) } } }
    }

    private var canStart: Bool {
        guard video != nil, swapFace || changeBackground || changeVoice else { return false }
        if swapFace && faceImage == nil { return false }
        if changeBackground && bgMode == .image && bgImage == nil { return false }
        if changeBackground && bgMode == .ai && bgPrompt.isEmpty { return false }
        if changeVoice && !(useClone ? cloneReference != nil : voice != nil) { return false }
        return true
    }

    private func start() {
        // Consentement obligatoire dès qu'un visage ou une voix est modifié.
        if swapFace || changeVoice { showConsent = true } else { enqueue(consent: false) }
    }

    private func enqueue(consent: Bool) {
        guard let video else { return }
        var options = TransformOptions(consentConfirmed: consent)
        if swapFace { options.referenceFace = faceImage?.cgImage }
        if changeBackground {
            switch bgMode {
            case .image: options.backgroundImage = bgImage.flatMap { CIImage(image: $0) }
            case .preset: options.backgroundImage = preset.image
            case .ai: options.backgroundPrompt = bgPrompt
            }
        }
        if changeVoice {
            if useClone, let ref = cloneReference, env.serverClient != nil {
                options.voice = VoiceOption(id: "clone", label: "Clone", language: language, engine: .clone)
                options.cloneReference = ref
            } else {
                options.voice = voice
            }
        }
        let images: ImageGenerating = imageEngineRaw == ImageEngineKind.playground.rawValue ? PlaygroundImageEngine() : MobileOImageEngine()
        let pipeline = TransformPipeline(editor: env.editor, images: images, server: env.serverClient, watermark: env.visibleWatermark)
        let opts = options
        queue.enqueue(kind: .transform, title: summary) { progress in
            try await pipeline.run(video: video, options: opts, progress: progress)
        }
    }

    private var summary: String {
        [swapFace ? "visage" : nil, changeBackground ? "décor" : nil, changeVoice ? "voix" : nil]
            .compactMap { $0 }.joined(separator: " + ").capitalized
    }
}

/// Banque de décors intégrée, générée par CoreImage (aucun fichier à embarquer, aucun droit d'auteur).
/// Remplaçable par de vraies photos libres de droits dans Assets.xcassets.
enum BackgroundPreset: String, CaseIterable, Identifiable {
    case rosePastel = "Rose pastel", argent = "Argent", coucher = "Coucher de soleil", nuit = "Nuit étoilée"
    var id: Self { self }

    var image: CIImage {
        let size = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        func gradient(_ a: CIColor, _ b: CIColor) -> CIImage {
            let f = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0, y: 1920),
                "inputColor0": a, "inputColor1": b])!
            return f.outputImage!.cropped(to: size)
        }
        switch self {
        case .rosePastel: return gradient(CIColor(red: 0.98, green: 0.85, blue: 0.87), CIColor(red: 1, green: 0.41, blue: 0.71))
        case .argent: return gradient(CIColor(red: 0.75, green: 0.75, blue: 0.75), CIColor(red: 0.91, green: 0.91, blue: 0.91))
        case .coucher: return gradient(CIColor(red: 0.98, green: 0.55, blue: 0.3), CIColor(red: 0.55, green: 0.25, blue: 0.6))
        case .nuit:
            let stars = CIFilter(name: "CIStarShineGenerator", parameters: ["inputCenter": CIVector(x: 700, y: 1500), "inputRadius": 8])!.outputImage!
            return stars.composited(over: gradient(CIColor(red: 0.05, green: 0.05, blue: 0.2), CIColor(red: 0.2, green: 0.1, blue: 0.35))).cropped(to: size)
        }
    }
}
