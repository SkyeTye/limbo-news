import SwiftUI
import UIKit

@MainActor
final class CheckModel: ObservableObject {
    @Published var check: CheckDetail?
    @Published var error: String?

    func load(_ id: String) async {
        do {
            let c = CheckDetail(try await LimboAPI.get("/api/check/\(id)"))
            check = c
            error = nil
            LiveCheck.sync(c)
        } catch let e as APIError {
            if !e.signedOut { error = e.message }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

enum CheckSide: String {
    case verdict, evidence
}

/// One check, answer first (Wrapped design, Round 5). While it runs, the checking screens (Round 3).
struct CheckView: View {
    let checkID: String
    var open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CheckModel()
    @State private var side: CheckSide = .verdict
    @State private var source: SourceItem?
    @State private var busy = false
    @State private var sharing = false
    @State private var shareURL: URL?
    @State private var shareError: String?
    // The printer: receipts on the page in the order they arrived; ones already there when the page opened stay still.
    @State private var shown: [String]?
    @State private var queue: [String] = []
    @State private var printingID: String?
    @State private var following = true
    // Follow-ups
    @State private var followUp = ""
    @State private var asked: [String] = []
    @FocusState private var askFocused: Bool

    private var look: CheckLook { model.check?.look ?? CheckLook(checkID: checkID, data: .null) }

    /// A finished page with the ask bar: a 0.7 finding, or nothing to check.
    private var hasBar: Bool {
        guard let c = model.check, c.finished else { return false }
        return c.has07 || isNothing(c)
    }

    private func isNothing(_ c: CheckDetail) -> Bool {
        c.finished && !c.stopped && !c.couldntOpen && (!c.noClaim.isEmpty || (c.claim.isEmpty && c.status != "error"))
    }

    var body: some View {
        ZStack {
            CheckBackground(look: look, dim: (model.check?.running ?? false) ? 0.25 : 0)
            TopScrim()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        page(proxy)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 60)
                    .padding(.bottom, 24)
                    .animation(.easeInOut(duration: 0.35), value: side)
                }
                .scrollDismissesKeyboard(.interactively)
                .modifier(StopsFollowing(following: $following))
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let c = model.check {
                        if c.running { StageBar(stage: c.stage) } else if hasBar { bottomArea(c) }
                    }
                }
                .onChange(of: model.check?.receipts.map(\.id) ?? []) { _, ids in landed(ids, proxy) }
                .onChange(of: askFocused) { _, on in
                    if on { withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("end", anchor: .bottom) } }
                }
                .onChange(of: asked) { _, _ in
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("end", anchor: .bottom) }
                }
                #if DEBUG
                .task(id: model.check?.id) {
                    if Demo.arg("demoScroll") == "end", model.check != nil {
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
                #endif
            }
        }
        .overlay(alignment: .top) { topBar }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { asked = FollowUps.load(checkID) }
        .task {
            await model.load(checkID)
            if shown == nil, model.check != nil { shown = model.check?.receipts.map(\.id) ?? [] }
            #if DEBUG
            if Demo.arg("demoSide") == "evidence" { side = .evidence }
            if let ref = Demo.arg("demoSource") { source = model.check?.sources.first { $0.id == ref } }
            if Demo.arg("demoFocus") != nil { askFocused = true }
            #endif
            while !Task.isCancelled, model.check?.running ?? true {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await model.load(checkID)
            }
        }
        .sheet(item: $source) { s in SourceSheet(source: s) }
        .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { if $0 == nil { shareURL = nil } })) { item in
            ShareSheet(items: [item.url])
        }
    }

    @ViewBuilder private func page(_ proxy: ScrollViewProxy) -> some View {
        if let c = model.check {
            if c.running {
                CheckingScreen(check: c, receipts: onPage(c), printingID: printingID, printerLabel: printerLabel(c))
            } else if c.couldntOpen {
                StateCard(label: "Couldn't open the post", title: "We can't see this post.",
                          text: "It may be private or deleted. If you can still watch it, try sharing it again, or send a screen recording.",
                          button: busy ? "Starting" : "Try again") { retry(c) }
                    .padding(.top, 40)
            } else if c.stopped {
                meta(c)
                StateCard(label: "Check stopped", title: "Something went wrong on our end.",
                          text: "Nothing you did. What we found so far is saved. Running it again starts a fresh check.",
                          button: busy ? "Starting" : "Run it again") { retry(c) }
            } else if isNothing(c) {
                meta(c)
                nothingCard(c)
                keepAskingCard(["Think there's a fact in it we missed? Ask below."], tappable: false)
                thread
            } else if c.has07 {
                meta(c)
                if side == .verdict {
                    verdictSide(c).transition(.opacity)
                } else {
                    evidenceSide(c).transition(.opacity)
                }
            } else {
                meta(c)
                olderCard(c)
            }
        } else if let error = model.error {
            StateCard(label: "Couldn't load", title: "This check didn't load.", text: error, button: "Try again") {
                Task { await model.load(checkID) }
            }
            .padding(.top, 40)
        } else {
            ProgressView().tint(Wrap.white).frame(maxWidth: .infinity).padding(.top, 120)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                    Text("Checks").font(.geist(15, .medium))
                }
                .foregroundStyle(Wrap.white)
                .padding(.leading, 12)
                .padding(.trailing, 16)
                .frame(height: 44)
                .background(.black.opacity(0.45), in: Capsule())
            }
            Spacer()
            if let c = model.check, c.running {
                ElapsedTimer(since: c.created)
            } else if let c = model.check, c.has07 && c.status != "error" {
                Button { Task { await share(c) } } label: {
                    Group {
                        if sharing { ProgressView().tint(Wrap.white) } else { Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .medium)) }
                    }
                    .foregroundStyle(Wrap.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Share this check")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 20)
        .background {
            // Scrolled content fades out under the floating buttons instead of colliding with them.
            LinearGradient(stops: [.init(color: Wrap.ink.opacity(0.96), location: 0),
                                   .init(color: Wrap.ink.opacity(0.88), location: 0.6),
                                   .init(color: Wrap.ink.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if let shareError {
                Text(shareError).font(.geist(12)).foregroundStyle(Wrap.white)
                    .padding(8).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                    .offset(y: 20).padding(.trailing, 14)
            }
        }
    }

    private func share(_ c: CheckDetail) async {
        sharing = true
        shareError = nil
        do {
            let out = try await LimboAPI.post("/api/check/\(c.id)/share")
            shareURL = URL(string: out["url"].string)
        } catch {
            shareError = error.localizedDescription
            Task { try? await Task.sleep(nanoseconds: 3_000_000_000); shareError = nil }
        }
        sharing = false
    }

    // MARK: Meta row

    private func meta(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                CoverThumb(checkID: c.id, name: c.thumb)
                Text([handle(c.creator), Platform.name(c.platform), When.checked(c.created)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.geist(13))
                    .foregroundStyle(Wrap.meta)
                    .lineLimit(1)
            }
            if !c.claim.isEmpty {
                Text("\u{201C}\(c.claim)\u{201D}")
                    .font(.geist(16))
                    .foregroundStyle(Wrap.quote)
                    .lineSpacing(2)
                    .shadow(color: .black.opacity(0.5), radius: 6, y: 1)
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Verdict side

    private func verdictSide(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                WrapLabel("Is it true")
                Text(c.headline)
                    .font(.archivo(headlineSize(c.headline)))
                    .foregroundStyle(look.accent)
                    .padding(.top, 10)
                    .padding(.bottom, c.parts.isEmpty ? 0 : 14)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                ForEach(c.parts) { p in PartRow(part: p) }
            }
            .wrapCard()
            if !c.keepAsking.isEmpty { keepAskingCard(c.keepAsking.filter { !asked.contains($0) }, tappable: true) }
            thread
            checkAgain(c)
        }
    }

    private func headlineSize(_ s: String) -> CGFloat {
        s.count <= 40 ? 32 : (s.count <= 70 ? 26 : 23)
    }

    private func keepAskingCard(_ qs: [String], tappable: Bool) -> some View {
        Group {
            if !qs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    WrapLabel("Keep asking")
                    ForEach(qs, id: \.self) { q in
                        if tappable {
                            Button { send(q) } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(q).font(.geist(15)).foregroundStyle(Wrap.white).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Wrap.label).padding(.top, 3)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(q).font(.geist(15)).foregroundStyle(Wrap.body)
                        }
                    }
                }
                .wrapCard(16)
            }
        }
    }

    // MARK: Evidence side

    private func evidenceSide(_ c: CheckDetail) -> some View {
        let chain = c.sources.filter { $0.ref.hasPrefix("S") }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("The evidence").font(.archivo(22)).foregroundStyle(look.accent).accessibilityAddTraits(.isHeader)
                Spacer()
                WrapLabel("\(c.sources.count) \(c.sources.count == 1 ? "source" : "sources")")
            }
            .padding(.horizontal, 2)
            if !c.who.isEmpty || !chain.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    WrapLabel("Where it comes from")
                    if !chain.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(chain.prefix(6).enumerated()), id: \.element.id) { i, s in
                                if i > 0 { Image(systemName: "arrow.left").font(.system(size: 9, weight: .bold)).foregroundStyle(Wrap.off) }
                                Circle().fill(Wrap.source(s.kind)).frame(width: 9, height: 9)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityHidden(true)
                    }
                    if !c.who.isEmpty { Text(c.who).font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2) }
                }
                .wrapCard()
            }
            if !c.settle.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    WrapLabel("What would settle it").padding(.bottom, 4)
                    ForEach(c.settle) { d in SettleRow(doc: d) }
                }
                .wrapCard()
            }
            if !c.sources.isEmpty {
                WrapLabel("Exact words from the sources").padding(.horizontal, 2).padding(.top, 4)
                ForEach(c.sources) { s in
                    Button { source = s } label: { SourceCard(source: s) }.buttonStyle(.plain)
                }
            }
            checkAgain(c)
        }
    }

    // MARK: Other endings

    private func nothingCard(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WrapLabel("What we found")
            Text(c.noClaim.lowercased().contains("opinion") ? "Nothing here to check. It's an opinion." : "Nothing here to check.")
                .font(.archivo(26))
                .foregroundStyle(look.accent)
                .fixedSize(horizontal: false, vertical: true)
            Text("We look for a fact the post rests on, like a number, an event or a quote. This post doesn't have one, so there's nothing to prove or disprove.")
                .font(.geist(15))
                .foregroundStyle(Wrap.body)
                .lineSpacing(2)
            if !c.noClaim.isEmpty {
                Text(c.noClaim).font(.geist(14)).foregroundStyle(Wrap.label).lineSpacing(2)
            }
        }
        .wrapCard()
    }

    private func olderCard(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WrapLabel("Older check")
            Text("This one only traced who said it.")
                .font(.archivo(23))
                .foregroundStyle(look.accent)
                .fixedSize(horizontal: false, vertical: true)
            Text("It didn't look for the documents that would settle it.")
                .font(.geist(15)).foregroundStyle(Wrap.body)
            if !c.headline.isEmpty {
                Text("Compared with where it started: \(c.headline)").font(.geist(14)).foregroundStyle(Wrap.label)
            }
            if !c.who.isEmpty { Text(c.who).font(.geist(14)).foregroundStyle(Wrap.body) }
            PillButton(title: busy ? "Starting" : "Check if it's true") { retry(c) }.padding(.top, 4)
        }
        .wrapCard()
    }

    private func retry(_ c: CheckDetail) {
        Task {
            busy = true
            if let out = try? await LimboAPI.post("/api/check/\(c.id)/retry", ["pipeline": "0.7"]) {
                let id = out["id"].string
                if !id.isEmpty { open(id) }
            }
            busy = false
        }
    }

    private func checkAgain(_ c: CheckDetail) -> some View {
        Button { retry(c) } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                Text(busy ? "Starting" : "Check again").font(.geist(14, .medium))
            }
            .foregroundStyle(Wrap.meta)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .disabled(busy)
    }

    // MARK: Follow-ups

    @ViewBuilder private var thread: some View {
        ForEach(Array(asked.enumerated()), id: \.offset) { _, q in
            VStack(alignment: .leading, spacing: 6) {
                WrapLabel("You asked")
                Text(q).font(.geist(16, .medium)).foregroundStyle(Wrap.white).lineSpacing(2)
                Text("Saved with this check. Limbo can't answer follow-ups yet, so nothing is checking it right now.")
                    .font(.geist(13.5))
                    .foregroundStyle(Wrap.label)
            }
            .wrapCard(16)
            .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
    }

    private func bottomArea(_ c: CheckDetail) -> some View {
        let canEvidence = c.has07 && !c.sources.isEmpty || c.has07 && !c.settle.isEmpty
        return HStack(spacing: 10) {
            SideToggle(side: $side, evidenceOn: canEvidence)
            HStack(spacing: 8) {
                TextField("", text: $followUp, prompt: Text("Ask about this").foregroundColor(Wrap.label))
                    .font(.geist(15))
                    .foregroundStyle(Wrap.white)
                    .focused($askFocused)
                    .submitLabel(.send)
                    .onSubmit { send(followUp) }
                Button { send(followUp) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Wrap.ink)
                        .frame(width: 32, height: 32)
                        .background(look.accent, in: Circle())
                }
                .opacity(followUp.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
                .accessibilityLabel("Send")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 44)
            .background(Wrap.toggle, in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.top, 22)
        .padding(.bottom, 8)
        .background {
            LinearGradient(stops: [.init(color: Color(hex: 0x0C0B0F).opacity(0), location: 0),
                                   .init(color: Color(hex: 0x0C0B0F).opacity(0.96), location: 0.55)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
    }

    private func send(_ text: String) {
        var q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        q = q.prefix(1).uppercased() + q.dropFirst()
        if !"?.!".contains(q.last!) { q += "?" }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        followUp = ""
        askFocused = false
        side = .verdict
        guard !asked.contains(q) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { asked.append(q) }
        FollowUps.save(checkID, asked)
    }

    // MARK: Printer

    private func landed(_ ids: [String], _ proxy: ScrollViewProxy) {
        guard let have = shown else {
            shown = ids
            return
        }
        let fresh = ids.filter { !have.contains($0) && !queue.contains($0) && $0 != printingID }
        guard !fresh.isEmpty else { return }
        queue += fresh
        if printingID == nil { printNext(proxy) }
    }

    private func printNext(_ proxy: ScrollViewProxy) {
        guard !queue.isEmpty else { printingID = nil; return }
        let id = queue.removeFirst()
        printingID = id
        shown = (shown ?? []) + [id]
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if following { withAnimation(.easeOut(duration: 0.35)) { proxy.scrollTo("printer", anchor: .bottom) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + PrintIn.duration + 0.25) {
            guard printingID == id else { return }
            printNext(proxy)
        }
    }

    private func onPage(_ c: CheckDetail) -> [SourceItem] {
        let byID = Dictionary(c.receipts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (shown ?? []).compactMap { byID[$0] }
    }

    private func printerLabel(_ c: CheckDetail) -> String {
        let n = onPage(c).count
        if c.phase == "answer" || c.phase == "done" { return "Writing the answer" }
        if c.status == "queued" { return "Waiting to start" }
        if printingID != nil, n > 0 { return "Printing source \(n)" }
        return "Looking for source \(n + 1)"
    }
}

func handle(_ creator: String) -> String {
    let t = creator.trimmingCharacters(in: .whitespaces)
    return t.isEmpty ? "" : (t.hasPrefix("@") ? t : "@" + t)
}

/// One part of the claim: the question, its result chip, and the line under it.
struct PartRow: View {
    let part: PartResult

    var body: some View {
        let (word, color) = Wrap.result(part.result)
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.bottom, 8)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(part.question).font(.geist(15, .semibold)).foregroundStyle(Wrap.white).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Chip(text: word, color: color)
            }
            if !part.line.isEmpty {
                Text(part.line).font(.geist(14)).foregroundStyle(Wrap.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }
}

/// A settling document: its name, status, and what it would show. Tap for who holds it and how to get it.
struct SettleRow: View {
    let doc: SettleDoc
    @State private var open = false

    var body: some View {
        let (word, color) = Wrap.docStatus(doc.status)
        Button { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } } label: {
            VStack(alignment: .leading, spacing: 6) {
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.vertical, 8)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(doc.name).font(.geist(15, .semibold)).foregroundStyle(Wrap.white).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Chip(text: word, color: color)
                }
                if !doc.wouldShow.isEmpty {
                    Text(doc.wouldShow).font(.geist(14)).foregroundStyle(Wrap.body).multilineTextAlignment(.leading)
                }
                if open {
                    VStack(alignment: .leading, spacing: 4) {
                        if !doc.reason.isEmpty { Text(doc.reason).font(.geist(14)).foregroundStyle(Wrap.white) }
                        if !doc.holder.isEmpty { Text("Held by \(doc.holder)").font(.geist(13)).foregroundStyle(Wrap.label) }
                        if !doc.howToGet.isEmpty { Text(doc.howToGet).font(.geist(13)).foregroundStyle(Wrap.label) }
                    }
                    .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A source's exact words, with a bar in its label color.
struct SourceCard: View {
    let source: SourceItem

    var body: some View {
        let color = Wrap.source(source.kind)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(source.name).font(.geist(14, .semibold)).foregroundStyle(Wrap.white).lineLimit(1)
                Spacer()
                if !source.date.isEmpty { Text(String(source.date.suffix(4))).font(.mono(11)).foregroundStyle(Wrap.label) }
            }
            Text(source.quote)
                .font(.geist(15))
                .foregroundStyle(Wrap.quote)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .lineLimit(6)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
            if !source.tells.isEmpty {
                Text(source.tells).font(.geist(13.5)).foregroundStyle(Wrap.body).multilineTextAlignment(.leading)
            }
            if !source.kindName.isEmpty { Chip(text: source.kindName, color: color) }
        }
        .wrapCard(16)
    }
}

/// Verdict / Evidence: the side you're on shows as an icon in a white pill, the other side as its word.
struct SideToggle: View {
    @Binding var side: CheckSide
    var evidenceOn = true

    var body: some View {
        HStack(spacing: 0) {
            segment(.verdict, icon: "checkmark", word: "Verdict")
            segment(.evidence, icon: "doc.text", word: "Evidence")
        }
        .padding(3)
        .background(Wrap.toggle, in: Capsule())
    }

    @ViewBuilder private func segment(_ s: CheckSide, icon: String, word: String) -> some View {
        let on = side == s
        let off = s == .evidence && !evidenceOn
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            side = s
        } label: {
            Group {
                if on {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Wrap.ink)
                        .frame(width: 46, height: 38)
                        .background(Wrap.white, in: Capsule())
                } else {
                    Text(word)
                        .font(.geist(14, .semibold))
                        .foregroundStyle(off ? Wrap.off : Wrap.meta)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(off)
        .accessibilityLabel(word)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A full card for an ending that isn't an answer (couldn't open, stopped).
struct StateCard: View {
    let label: String
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel(label)
            Text(title).font(.archivo(24)).foregroundStyle(Wrap.white).fixedSize(horizontal: false, vertical: true)
            Text(text).font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2)
            PillButton(title: button, action: action).padding(.top, 4)
        }
        .wrapCard(20)
    }
}

struct PillButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.geist(15, .semibold))
                .padding(.horizontal, 20)
                .frame(height: 44)
                .background(Wrap.white, in: Capsule())
                .foregroundStyle(Wrap.ink)
        }
    }
}

/// m:ss since the check started.
struct ElapsedTimer: View {
    let since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let s = max(0, Int(t.date.timeIntervalSince(since ?? t.date)))
            Text(s >= 3600 ? "\(s / 3600)h" : String(format: "%d:%02d", s / 60, s % 60))
                .font(.mono(13, .medium))
                .monospacedDigit()
                .foregroundStyle(Wrap.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(.black.opacity(0.45), in: Capsule())
        }
        .accessibilityLabel("Time so far")
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
