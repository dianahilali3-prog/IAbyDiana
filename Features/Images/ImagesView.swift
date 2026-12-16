import SwiftUI
import PhotosUI

struct ImagesView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var queue: JobQueue
    @AppStorage("imageEngine") private var engineRaw = ImageEngineKind.mobileO.rawValue
    @State private var prompt = ""
    @State private var style: VisualStyle = .realiste
    @State private var editItem: PhotosPickerItem?
    @State private var editSource: UIImage?
    @State private var instruction = ""
    private var mobileO: MobileOService { .shared }

    private var engine: ImageEngineKind { ImageEngineKind(rawValue: engineRaw) ?? .mobileO }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    Picker("Moteur", selection: $engineRaw) {
                        ForEach(ImageEngineKind.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }.pickerStyle(.segmented)
                    Text(engine.explanation).font(.caption).foregroundStyle(.secondary)
                    if engine == .mobileO && !mobileO.modelsReady {
                        NavigationLink("Télécharger Mobile-O (Réglages › Modèles)") { ModelsView() }.font(.callout)
                    }
                }
                Card {
                    Text("Créer une image").font(.headline)
                    TextField("Une licorne argentée dans un jardin rose…", text: $prompt, axis: .vertical)
                        .lineLimit(2...4).textFieldStyle(.roundedBorder)
                    Picker("Style", selection: $style) { ForEach(VisualStyle.allCases) { Text($0.rawValue).tag($0) } }
                    Button("Générer") { generate() }.buttonStyle(PinkButtonStyle()).disabled(prompt.isEmpty)
                }
                Card {
                    Text("Modifier une image").font(.headline)
                    Text("Via Image Playground (Apple) : la version publique de Mobile-O ne contient pas le code d'édition.")
                        .font(.caption).foregroundStyle(.secondary)
                    PhotosPicker(selection: $editItem, matching: .images) {
                        Label(editSource == nil ? "Choisir une image" : "Changer d'image", systemImage: "photo")
                    }
                    if let editSource {
                        Image(uiImage: editSource).resizable().scaledToFit().frame(maxHeight: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    TextField("Ex. : ajoute des fleurs roses", text: $instruction).textFieldStyle(.roundedBorder)
                    Button("Appliquer") { edit() }.buttonStyle(PinkButtonStyle())
                        .disabled(editSource == nil || instruction.isEmpty)
                }
                Card {
                    Text("Résultats").font(.headline)
                    if !mobileO.status.isEmpty { Text(mobileO.status).font(.caption) }
                    ForEach(queue.jobs.filter { $0.kind == .image }) { job in
                        JobRow(job: job)
                        if case .done(let url) = job.state, let img = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Images")
        .girlyBackground()
        .onChange(of: editItem) { _, item in
            Task { if let d = try? await item?.loadTransferable(type: Data.self) { editSource = UIImage(data: d) } }
        }
    }

    private func generate() {
        let p = prompt, s = style, wm = env.visibleWatermark
        let gen: ImageGenerating = engine == .mobileO ? MobileOImageEngine() : PlaygroundImageEngine()
        queue.enqueue(kind: .image, title: "\(engine.rawValue) · \(s.rawValue) · \(p)") { _ in
            let image = try await gen.generate(prompt: p, style: s, seed: nil)
            await AuditLog.shared.record("image.generate", ["engine": "\(type(of: gen))", "style": s.rawValue])
            return try saveGenerated(image, style: s, watermark: wm)
        }
    }

    private func edit() {
        guard let cg = editSource?.cgImage else { return }
        let i = instruction, s = style, wm = env.visibleWatermark
        queue.enqueue(kind: .image, title: "Édition · \(i)") { _ in
            try saveGenerated(try await PlaygroundImageEngine().edit(image: cg, instruction: i, style: s), style: nil, watermark: wm)
        }
    }
}
