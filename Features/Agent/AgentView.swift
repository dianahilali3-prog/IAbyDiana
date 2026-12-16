import SwiftUI

struct ChatMessage: Identifiable {
    let id = UUID()
    let fromUser: Bool
    var text: String
    var sources: [WebSearchResult] = []
    var images: [ImageResult] = []
}

@MainActor
final class AgentViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = [
        ChatMessage(fromUser: false, text: "Coucou ✨ Je peux chercher des infos sur le web ou trouver des images de référence pour tes créations.")
    ]
    @Published var status: String?
    @Published var busy = false
    private let brain: AgentBrain
    let unavailableReason: String?
    var brainName: String { brain.name }

    init() {
        brain = AgentFactory.make()
        unavailableReason = AgentFactory.unavailableReason
    }

    func send(_ text: String) {
        guard !text.isEmpty, !busy else { return }
        messages.append(ChatMessage(fromUser: true, text: text))
        messages.append(ChatMessage(fromUser: false, text: ""))
        let index = messages.count - 1
        busy = true
        Task {
            do {
                let answer = try await brain.reply(to: text) { [weak self] event in
                    Task { @MainActor in
                        guard let self else { return }
                        switch event {
                        case .status(let s): self.status = s
                        case .sources(let r): self.messages[index].sources = r
                        case .images(let i): self.messages[index].images = i
                        }
                    }
                }
                messages[index].text = answer
            } catch {
                messages[index].text = "Oups : \(error.localizedDescription)"
            }
            status = nil; busy = false
        }
    }
}

struct AgentView: View {
    @StateObject private var vm = AgentViewModel()
    @State private var input = ""
    @State private var saved: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text(vm.brainName).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        if let reason = vm.unavailableReason {
                            Text(reason + " L'agent fonctionne en mode simplifié.").font(.caption2).foregroundStyle(.orange)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(vm.messages) { bubble($0).id($0.id) }
                        if let s = vm.status {
                            HStack { ProgressView(); Text(s).font(.caption) }.padding(.horizontal)
                        }
                    }
                    .padding()
                }
                .onChange(of: vm.messages.count) { _, _ in withAnimation { proxy.scrollTo(vm.messages.last?.id) } }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    quick("🔎 Trouve des infos sur… ", prefill: "Trouve des informations sur ")
                    quick("🖼️ Cherche une image de… ", prefill: "Cherche une image de ")
                }.padding(.horizontal)
            }
            HStack {
                TextField("Écris ton message…", text: $input, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button { vm.send(input); input = "" } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .frame(minWidth: 44, minHeight: 44).disabled(vm.busy || input.isEmpty)
            }
            .padding()
        }
        .navigationTitle("Agent")
        .girlyBackground()
    }

    private func quick(_ label: String, prefill: String) -> some View {
        Button(label) { input = prefill }
            .font(.caption).padding(.horizontal, 12).frame(minHeight: 36)
            .background(Theme.pink, in: Capsule())
    }

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        VStack(alignment: m.fromUser ? .trailing : .leading, spacing: 8) {
            if !m.text.isEmpty {
                Text(LocalizedStringKey(m.text)).padding(12)
                    .background(m.fromUser ? Theme.accent.opacity(0.85) : .white, in: RoundedRectangle(cornerRadius: 20))
                    .foregroundStyle(m.fromUser ? .white : .primary)
            }
            if !m.sources.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(m.sources.enumerated()), id: \.offset) { i, s in
                        if let url = URL(string: s.url) { Link("[\(i + 1)] \(s.title)", destination: url).font(.caption).lineLimit(1) }
                    }
                }
            }
            if !m.images.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(m.images) { img in
                            VStack {
                                AsyncImage(url: URL(string: img.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Theme.silverLight }
                                    .frame(width: 120, height: 120).clipShape(RoundedRectangle(cornerRadius: 14))
                                Text(img.license).font(.caption2)
                                Button(saved.contains(img.id) ? "Enregistrée ✓" : "Télécharger") {
                                    Task { if (try? await WebTools.download(img)) != nil { saved.insert(img.id) } }
                                }
                                .font(.caption).disabled(saved.contains(img.id))
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: m.fromUser ? .trailing : .leading)
    }
}
