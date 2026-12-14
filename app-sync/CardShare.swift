import MessageUI
import Photos
import SwiftUI
import UniformTypeIdentifiers

// Share this card: the card is a picture. It's fetched once, as soon as a finished check opens, and kept on
// the phone, so tapping Share shows it at once with three plain choices: save, copy, or text it.

/// A card ready to share.
struct CardPicture: Identifiable {
    let id: String
    let png: Data
    let image: UIImage
}

/// Card pictures by check, in memory and on disk. Asking twice for the same card waits on the first fetch.
@MainActor
enum CardCache {
    private static var memory: [String: CardPicture] = [:]
    private static var fetching: [String: Task<CardPicture?, Never>] = [:]

    private static func file(_ id: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("cards-v3", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_") + ".png")
    }

    static func ready(_ id: String) -> CardPicture? {
        if let c = memory[id] { return c }
        if let d = try? Data(contentsOf: file(id)), let img = UIImage(data: d) {
            let c = CardPicture(id: id, png: d, image: img)
            memory[id] = c
            return c
        }
        return nil
    }

    static func get(_ id: String) async -> CardPicture? {
        if let c = ready(id) { return c }
        if let t = fetching[id] { return await t.value }
        let t = Task<CardPicture?, Never> {
            // The server draws the card (on the check's own background) behind its private share link.
            guard let out = try? await LimboAPI.post("/api/check/\(id)/share") else { return nil }
            let link = URL(string: out["url"].string)
            guard let url = URL(string: out["image"].string) ?? link.flatMap({ URL(string: $0.absoluteString + "/card.png") }) else { return nil }
            let got = try? await URLSession.shared.data(from: url)
            guard let data = got?.0, let img = UIImage(data: data) else { return nil }
            try? data.write(to: file(id))
            return CardPicture(id: id, png: data, image: img)
        }
        fetching[id] = t
        let c = await t.value
        fetching[id] = nil
        if let c { memory[id] = c }
        return c
    }
}

/// The card, big, with save, copy and text under it. Nothing else.
struct CardShareSheet: View {
    let card: CardPicture
    @Environment(\.dismiss) private var dismiss
    @State private var done: String?
    @State private var texting = false

    var body: some View {
        VStack(spacing: 22) {
            Capsule().fill(.white.opacity(0.25)).frame(width: 36, height: 5).padding(.top, 8)
            Image(uiImage: card.image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 36)
                .accessibilityLabel("The check card")
            HStack(spacing: 28) {
                choice("Save", "arrow.down.to.line") { save() }
                choice("Copy", "doc.on.doc") {
                    UIPasteboard.general.image = card.image
                    finish("Copied")
                }
                if MFMessageComposeViewController.canSendText() && MFMessageComposeViewController.canSendAttachments() {
                    choice("Text", "message") { texting = true }
                }
            }
            Text(done ?? " ")
                .font(.geist(13.5, .medium)).foregroundStyle(Wrap.label)
                .animation(.easeInOut(duration: 0.2), value: done)
                .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Ink.card)
        .sheet(isPresented: $texting) {
            MessageSheet(png: card.png) { sent in
                texting = false
                if sent { finish("Sent") }
            }
            .ignoresSafeArea()
        }
    }

    private func choice(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Wrap.ink)
                    .frame(width: 58, height: 58)
                    .background(Wrap.white, in: Circle())
                Text(title).font(.geist(13.5, .medium)).foregroundStyle(Wrap.white)
            }
        }
        .buttonStyle(.plain)
    }

    private func save() {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in done = "Allow Limbo to add photos in Settings" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: card.png, options: nil)
            } completionHandler: { ok, _ in
                Task { @MainActor in
                    if ok { finish("Saved to Photos") } else { done = "Couldn't save it" }
                }
            }
        }
    }

    private func finish(_ text: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        done = text
    }
}

/// Messages, with the card already attached.
struct MessageSheet: UIViewControllerRepresentable {
    let png: Data
    var finished: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.messageComposeDelegate = context.coordinator
        vc.addAttachmentData(png, typeIdentifier: UTType.png.identifier, filename: "Limbo check.png")
        return vc
    }

    func updateUIViewController(_ vc: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let finished: (Bool) -> Void
        init(finished: @escaping (Bool) -> Void) { self.finished = finished }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            finished(result == .sent)
        }
    }
}
