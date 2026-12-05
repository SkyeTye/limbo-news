import SwiftUI

@MainActor
final class CheckModel: ObservableObject {
    @Published var check: CheckDetail?
    @Published var error: String?

    func load(_ id: String) async {
        do {
            check = CheckDetail(try await LimboAPI.get("/api/check/\(id)"))
            error = nil
        } catch let e as APIError {
            if !e.signedOut { error = e.message }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

enum CheckSheet: String, Identifiable {
    case doIt, know, settle
    var id: String { rawValue }
}

struct CheckView: View {
    let checkID: String
    var open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CheckModel()
    @State private var sheet: CheckSheet?
    @State private var busy = false

    var body: some View {
        ZStack(alignment: .top) {
            background
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let c = model.check {
                        header(c)
                        if c.running {
                            progress(c)
                        } else if c.status == "error" || c.claim.isEmpty {
                            problem(c)
                        } else {
                            answer(c)
                            rows(c)
                        }
                    } else if let error = model.error {
                        Text(error).font(.geist(15)).foregroundStyle(Ink.muted).padding(.top, 40)
                    } else {
                        ProgressView().tint(Ink.text).frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 64)
                .padding(.bottom, 40)
            }
            topBar
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await model.load(checkID)
            while !Task.isCancelled, model.check?.running ?? true {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await model.load(checkID)
            }
        }
        .sheet(item: $sheet) { which in
            if let c = model.check {
                CheckSheetView(which: which, check: c)
            }
        }
    }

    private var background: some View {
        ZStack {
            Ink.page
            if let c = model.check, c.frame != nil {
                FrameImage(checkID: c.id, name: c.frame)
                    .blur(radius: 26)
                    .brightness(-0.25)
                    .saturation(0.8)
                    .scaleEffect(1.25)
                Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.55)
            }
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                    Text("Checks").font(.geist(15, .medium))
                }
                .foregroundStyle(Ink.text)
                .padding(.leading, 10)
                .padding(.trailing, 14)
                .frame(height: 44)
                .glass(22)
            }
            Spacer()
            if let c = model.check, let url = URL(string: c.url), !c.url.isEmpty {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Ink.text)
                        .frame(width: 44, height: 44)
                        .glass(22)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }

    private func header(_ c: CheckDetail) -> some View {
        HStack(spacing: 14) {
            Stamp(checkID: c.id, frame: c.frame, platform: c.platform, creator: c.creator, width: 78)
            VStack(alignment: .leading, spacing: 5) {
                Text(c.claim.isEmpty ? "Reading the video" : "\u{201C}\(c.claim)\u{201D}")
                    .font(.geist(16, .semibold))
                    .foregroundStyle(Ink.text)
                    .lineSpacing(2)
                Text([c.creator, When.checked(c.created)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.geist(12.5))
                    .foregroundStyle(Ink.muted)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private func progress(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    MonoLabel(c.status == "queued" ? "Waiting" : "Checking")
                    Spacer()
                    if !c.receipts.isEmpty { MonoLabel("\(c.receipts.count) \(c.receipts.count == 1 ? "source" : "sources")") }
                }
                PulsingTrack(stage: c.stage)
                if !c.step.isEmpty {
                    Text(c.step).font(.geist(13)).foregroundStyle(Ink.muted)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(24)
            VStack(spacing: 10) {
                ForEach(c.receipts) { r in
                    Receipt(source: r).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .animation(.spring(response: 0.5, dampingFraction: 0.8), value: c.receipts)
        }
    }

    private func problem(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(c.status == "error" ? "This check stopped" : "Nothing to check")
            Text(c.status == "error" ? (c.error.isEmpty ? "Something went wrong." : c.error) :
                    "Limbo didn't find a checkable claim in this video. Opinions, jokes and predictions aren't checked.")
                .font(.geist(15))
                .foregroundStyle(Ink.soft)
            if c.status == "error" { againButton(c) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(24)
    }

    private func answer(_ c: CheckDetail) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Ink.lilacSoft, Ink.sky], startPoint: .leading, endPoint: .trailing).frame(height: 4)
            VStack(alignment: .leading, spacing: 10) {
                if !c.who.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        MonoLabel("Who said it")
                        Text(c.who).font(.geist(14.5)).foregroundStyle(Ink.soft).lineSpacing(2)
                    }
                    Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                }
                MonoLabel("Is it true")
                if c.has07 {
                    if !c.headline.isEmpty {
                        Text(c.headline)
                            .font(.geist(21, .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(Ink.text)
                            .lineSpacing(2)
                    }
                    ForEach(Array(c.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.geist(14.5)).foregroundStyle(Ink.text).lineSpacing(2)
                    }
                } else {
                    Text("This older check only traced who said it. It didn't look for the documents that would settle it.")
                        .font(.geist(15))
                        .foregroundStyle(Ink.soft)
                    if !c.headline.isEmpty {
                        Text("Compared with where it started: \(c.headline)")
                            .font(.geist(13))
                            .foregroundStyle(Ink.muted)
                    }
                    againButton(c, label: "Check if it's true")
                }
                if !c.sources.isEmpty {
                    Text("\(c.sources.count) \(c.sources.count == 1 ? "source" : "sources")")
                        .font(.mono(12))
                        .foregroundStyle(Ink.muted)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(24)
    }

    private func againButton(_ c: CheckDetail, label: String = "Try again") -> some View {
        Button {
            Task {
                busy = true
                if let out = try? await LimboAPI.post("/api/check/\(c.id)/retry", ["pipeline": "0.7"]) {
                    let id = out["id"].string
                    if !id.isEmpty { open(id) }
                }
                busy = false
            }
        } label: {
            Text(busy ? "Starting" : label)
                .font(.geist(15, .semibold))
                .padding(.horizontal, 18)
                .frame(height: 42)
                .background(Ink.text)
                .foregroundStyle(Ink.page)
                .clipShape(Capsule())
        }
        .disabled(busy)
        .padding(.top, 4)
    }

    @ViewBuilder private func rows(_ c: CheckDetail) -> some View {
        let items: [(CheckSheet, String, String)] = [
            (.doIt, "What you can do", c.canDo.isEmpty ? "" : "\(c.canDo.count) \(c.canDo.count == 1 ? "step" : "steps")"),
            (.know, "How we know", c.sources.isEmpty ? "" : "\(c.sources.count) \(c.sources.count == 1 ? "source" : "sources")"),
            (.settle, "What would settle it", c.settle.isEmpty ? "" : "\(c.settle.count) \(c.settle.count == 1 ? "document" : "documents")"),
        ].filter { !$0.2.isEmpty }
        if !items.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    if i > 0 { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
                    Button { sheet = item.0 } label: {
                        HStack(spacing: 10) {
                            Text(item.1).font(.geist(16, .medium)).foregroundStyle(Ink.text)
                            Spacer()
                            if item.0 == .know {
                                HStack(spacing: 3) {
                                    ForEach(c.sources.prefix(8)) { s in
                                        Circle().fill(Ink.label(s.kind)).frame(width: 6, height: 6)
                                    }
                                }
                            }
                            Text(item.2).font(.mono(13)).foregroundStyle(Ink.muted)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.muted)
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .glass(22)
        }
    }
}

/// A source printed like a receipt while the check runs.
struct Receipt: View {
    let source: SourceItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(source.name.uppercased()).lineLimit(1)
                Spacer()
                Text(source.date)
            }
            .font(.mono(10))
            .tracking(0.6)
            .foregroundStyle(Color(hex: 0x4A4A52))
            Text(source.title.isEmpty ? source.passage : source.title)
                .font(.geist(14))
                .foregroundStyle(Ink.paperInk)
                .lineLimit(3)
            if !source.kindName.isEmpty {
                Text(source.kindName.uppercased())
                    .font(.mono(9.5))
                    .tracking(0.6)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Ink.label(source.kind))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.white, Ink.paper], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
    }
}
