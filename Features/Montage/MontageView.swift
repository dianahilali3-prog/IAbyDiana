import SwiftUI
import UniformTypeIdentifiers
import AVKit
import PhotosUI

struct MontageView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var queue: JobQueue
    @State private var clips: [Clip] = []
    @State private var picker: [PhotosPickerItem] = []
    @State private var voiceOver: URL?
    @State private var showVoiceImporter = false
    @State private var selected: Clip.ID?
    @State private var preview: AVPlayer?

    var body: some View {
        List {
            if let preview {
                VideoPlayer(player: preview).frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radius)).listRowBackground(Color.clear)
            }
            Section("Timeline") {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(clips) { clip in
                            Text(clip.name).font(.caption2).lineLimit(1)
                                .padding(10).frame(width: 110, height: 60)
                                .background(selected == clip.id ? Theme.accent.opacity(0.4) : Theme.pink,
                                            in: RoundedRectangle(cornerRadius: 14))
                                .onTapGesture { selected = clip.id; preview = AVPlayer(url: clip.url) }
                        }
                    }
                }
                ForEach($clips) { $clip in
                    ClipTrimRow(clip: $clip)
                }
                .onMove { clips.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { clips.remove(atOffsets: $0) }
                PhotosPicker(selection: $picker, matching: .videos) {
                    Label("Ajouter des clips", systemImage: "plus.circle.fill")
                }
            }
            Section("Voix off") {
                Button(voiceOver?.lastPathComponent ?? "Choisir un fichier audio") { showVoiceImporter = true }
                if voiceOver != nil { Button("Retirer la voix off", role: .destructive) { voiceOver = nil } }
            }
            Section {
                Button("Exporter en MP4") { export() }
                    .buttonStyle(PinkButtonStyle()).disabled(clips.isEmpty)
                    .listRowBackground(Color.clear)
            }
            Section("Exports") { ForEach(queue.jobs.filter { $0.kind == .export }) { JobRow(job: $0) } }
        }
        .navigationTitle("Montage")
        .toolbar { EditButton() }
        .girlyBackground()
        .onChange(of: picker) { _, items in Task { await importClips(items) } }
        .fileImporter(isPresented: $showVoiceImporter, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result, url.startAccessingSecurityScopedResource() {
                let dest = WorkDir.temp(url.pathExtension)
                try? FileManager.default.copyItem(at: url, to: dest)
                url.stopAccessingSecurityScopedResource()
                voiceOver = dest
            }
        }
    }

    private func importClips(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let movie = try? await item.loadTransferable(type: MovieFile.self) { clips.append(Clip(url: movie.url)) }
        }
        picker = []
    }

    private func export() {
        let clips = clips, voice = voiceOver, editor = env.editor, wm = env.visibleWatermark
        queue.enqueue(kind: .export, title: "Montage de \(clips.count) clip(s)") { _ in
            let c = try await editor.build(clips: clips, voiceOver: voice, originalVolume: voice == nil ? 1 : 0.3)
            return try await editor.export(c, watermark: wm)
        }
    }
}

/// Coupe début/fin d'un clip.
struct ClipTrimRow: View {
    @Binding var clip: Clip
    @State private var duration: Double = 1

    var body: some View {
        VStack(alignment: .leading) {
            Text(clip.name).font(.subheadline.weight(.medium))
            HStack {
                Text("Début").font(.caption)
                Slider(value: Binding(get: { clip.start.seconds },
                                      set: { clip.start = CMTime(seconds: min($0, endSeconds - 0.1), preferredTimescale: 600) }),
                       in: 0...max(0.1, duration))
            }
            HStack {
                Text("Fin").font(.caption)
                Slider(value: Binding(get: { endSeconds },
                                      set: { clip.end = CMTime(seconds: max($0, clip.start.seconds + 0.1), preferredTimescale: 600) }),
                       in: 0...max(0.1, duration))
            }
            Text(String(format: "%.1f s → %.1f s", clip.start.seconds, endSeconds)).font(.caption2).foregroundStyle(.secondary)
        }
        .task { duration = (try? await AVURLAsset(url: clip.url).load(.duration).seconds) ?? 1 }
    }

    private var endSeconds: Double { clip.end?.seconds ?? duration }
}

/// Transferable pour importer une vidéo depuis Photos.
struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let dest = WorkDir.temp(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return MovieFile(url: dest)
        }
    }
}
