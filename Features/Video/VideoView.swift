import SwiftUI
import PhotosUI

/// Un prompt de la liste multi-prompts.
struct PromptDraft: Identifiable {
    let id = UUID()
    var text = ""
    var style: VisualStyle = .cinematique
    var seconds: Double = 8
    var imageItem: PhotosPickerItem?
    var image: UIImage?
}

struct VideoView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var queue: JobQueue
    @AppStorage("videoEngineV3") private var engineRaw = VideoEngineKind.diana.rawValue
    @AppStorage("imageEngine") private var imageEngineRaw = ImageEngineKind.mobileO.rawValue
    @State private var drafts: [PromptDraft] = [PromptDraft()]

    private var engine: VideoEngineKind { VideoEngineKind(rawValue: engineRaw) ?? .diana }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    Picker("Moteur", selection: $engineRaw) {
                        ForEach(VideoEngineKind.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }.pickerStyle(.menu)
                    Text(engine.explanation).font(.caption).foregroundStyle(.secondary)
                    if engine == .server && env.serverClient == nil {
                        Label("Configurez le serveur dans Réglages.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                    if engine == .sora && !SoraModels.isInstalled {
                        Label("Les modèles vidéo (~11 Go) se téléchargent automatiquement : garde l'app ouverte en Wi-Fi.", systemImage: "arrow.down.circle").font(.caption).foregroundStyle(.orange)
                    }
                    Text("Astuce : écris une scène par ligne pour enchaîner plusieurs plans.").font(.caption2)
                }
                ForEach($drafts) { $draft in
                    PromptCard(draft: $draft) { drafts.removeAll { $0.id == draft.id } }
                }
                Button { drafts.append(PromptDraft()) } label: { Label("Ajouter un prompt", systemImage: "plus.circle") }
                    .frame(minHeight: 44)
                Button("Tout générer (\(readyDrafts.count))") { launchAll() }
                    .buttonStyle(PinkButtonStyle())
                    .disabled(readyDrafts.isEmpty || (engine == .server && env.serverClient == nil))
                Card {
                    Text("File d'attente").font(.headline)
                    Text("Une génération lourde à la fois (mémoire) ; les autres attendent leur tour.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(queue.jobs.filter { $0.kind == .video }) { JobRow(job: $0) }
                }
            }
            .padding()
        }
        .navigationTitle("Vidéo")
        .girlyBackground()
    }

    private var readyDrafts: [PromptDraft] { drafts.filter { !$0.text.isEmpty || $0.image != nil } }

    private func launchAll() {
        let images: ImageGenerating = imageEngineRaw == ImageEngineKind.playground.rawValue ? PlaygroundImageEngine() : MobileOImageEngine()
        let server = env.serverClient.map { ServerVideoEngine(client: $0, editor: env.editor) }
        let editor = env.editor
        let kind = engine
        for d in readyDrafts {
            let req = VideoRequest(prompt: d.text, style: d.style, seconds: d.seconds, startImage: d.image?.cgImage)
            queue.enqueue(kind: .video, title: "\(d.style.rawValue) · \(Int(d.seconds)) s · \(d.text)") { progress in
                let url: URL
                switch kind {
                case .diana:
                    url = try await DianaMotionEngine(images: images).generate(req, progress: progress)
                case .sora:
                    url = try await SoraVideoEngine(editor: editor).generate(req, progress: progress)
                case .animated:
                    url = try await AnimatedVideoEngine(images: images).generate(req, progress: progress)
                case .server:
                    guard let server else { throw DianaError.serverUnavailable }
                    url = try await server.generate(req, progress: progress)
                }
                await AuditLog.shared.record("video.generate", ["engine": kind.rawValue, "style": req.style.rawValue])
                return url
            }
        }
    }
}

struct PromptCard: View {
    @Binding var draft: PromptDraft
    var onDelete: () -> Void

    var body: some View {
        Card {
            HStack {
                Text("Prompt").font(.headline)
                Spacer()
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.frame(minWidth: 44, minHeight: 44)
            }
            TextField("Décris la scène (une ligne par scène)…", text: $draft.text, axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.roundedBorder)
            Picker("Style", selection: $draft.style) {
                ForEach(VisualStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            HStack {
                Text("Durée : \(Int(draft.seconds)) s")
                Slider(value: $draft.seconds, in: 2...15, step: 1)
            }
            HStack {
                PhotosPicker(selection: $draft.imageItem, matching: .images) {
                    Label(draft.image == nil ? "Image de départ (optionnel)" : "Changer l'image", systemImage: "photo")
                }
                if let img = draft.image {
                    Image(uiImage: img).resizable().scaledToFill().frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .onChange(of: draft.imageItem) { _, item in
            Task {
                if let data = try? await item?.loadTransferable(type: Data.self) { draft.image = UIImage(data: data) }
            }
        }
    }
}
