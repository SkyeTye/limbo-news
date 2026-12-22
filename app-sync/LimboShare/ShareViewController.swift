import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sheet that opens when you share a video to Limbo.
/// This build only reads the link. Starting a check comes in a later build.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let sheet = ShareSheet(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: sheet)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        model.load(items.flatMap { $0.attachments ?? [] })
    }
}

final class ShareModel: ObservableObject {
    @Published var link: String?
    @Published var failed = false

    func load(_ providers: [NSItemProvider]) {
        let urlType = UTType.url.identifier
        let textType = UTType.plainText.identifier
        if let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(urlType) }) {
            p.loadItem(forTypeIdentifier: urlType) { [weak self] item, _ in
                self?.finish((item as? URL)?.absoluteString)
            }
        } else if let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(textType) }) {
            p.loadItem(forTypeIdentifier: textType) { [weak self] item, _ in
                self?.finish((item as? String).flatMap(Self.firstLink))
            }
        } else {
            finish(nil)
        }
    }

    private func finish(_ found: String?) {
        DispatchQueue.main.async {
            self.link = found
            self.failed = found == nil
        }
    }

    static func firstLink(in text: String) -> String? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.firstMatch(in: text, range: range)?.url?.absoluteString
    }
}

struct ShareSheet: View {
    @ObservedObject var model: ShareModel
    var done: () -> Void

    var body: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                Text("LIMBO")
                    .font(.mono(11))
                    .tracking(1.1)
                    .foregroundStyle(Ink.muted)
                if let link = model.link {
                    Text("Got the link")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Ink.text)
                    Text(link)
                        .font(.mono(12, .regular))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(2)
                    Text("Checks will start from here in the next build.")
                        .font(.system(size: 15))
                        .foregroundStyle(Ink.muted)
                } else if model.failed {
                    Text("No link in what you shared")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Ink.text)
                } else {
                    ProgressView().tint(Ink.text)
                }
                Button(action: done) {
                    Text("Done")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Ink.text)
                        .foregroundStyle(Ink.page)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(.top, 4)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.card)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(10)
        }
        .preferredColorScheme(.dark)
    }
}
