import SwiftUI
import UIKit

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
    /// Receipts already on the page. Ones that arrive later print in.
    @State private var seen: Set<String>?
    @State private var printingUntil = Date.distantPast
    /// While it runs the page follows the printer, until you scroll yourself.
    @State private var following = true
    @State private var followUp = ""
    @State private var asked: [String] = []
    @FocusState private var askFocused: Bool

    private var finished: Bool {
        guard let c = model.check else { return false }
        return !c.running && c.status != "error" && !c.claim.isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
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
                            thread
                        }
                    } else if let error = model.error {
                        Text(error).font(.geist(15)).foregroundStyle(Ink.muted).padding(.top, 40)
                    } else {
                        ProgressView().tint(Ink.text).frame(maxWidth: .infinity).padding(.top, 60)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 12)
                .padding(.top, 64)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .modifier(StopsFollowing(following: $following))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if finished { followUpBar }
            }
            .onChange(of: model.check?.receipts.map(\.id) ?? []) { _, ids in
                landed(ids, proxy)
            }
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
        .overlay(alignment: .top) {
            topBar
                .background {
                    // a soft fade so text scrolling under the floating buttons stays readable:
                    // dark from the top of the screen down past the buttons, then fading out
                    LinearGradient(stops: [.init(color: Ink.page.opacity(0.96), location: 0),
                                           .init(color: Ink.page.opacity(0.92), location: 0.72),
                                           .init(color: Ink.page.opacity(0), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(.bottom, -28)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
        }
        // In the background, so the blurred frame can't widen the page past the screen.
        .background { background }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { asked = FollowUps.load(checkID) }
        .task {
            await model.load(checkID)
            if seen == nil, model.check != nil { seen = Set(model.check?.receipts.map(\.id) ?? []) }
            #if DEBUG
            if let which = Demo.arg("demoSheet").flatMap(CheckSheet.init(rawValue:)) { sheet = which }
            if Demo.arg("demoFocus") != nil { askFocused = true }
            #endif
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
        Ink.page
            .overlay {
                if let c = model.check, c.frame != nil {
                    FrameImage(checkID: c.id, name: c.frame)
                        .blur(radius: 26)
                        .brightness(-0.25)
                        .saturation(0.8)
                        .scaleEffect(1.25)
                    Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255).opacity(0.55)
                }
            }
            .clipped()
            .ignoresSafeArea()
    }

    /// A new source came in: print it, buzz, and keep the printer in view.
    private func landed(_ ids: [String], _ proxy: ScrollViewProxy) {
        guard let known = seen else {
            seen = Set(ids)  // what was already there when the page opened stays still
            return
        }
        let fresh = ids.filter { !known.contains($0) }
        guard !fresh.isEmpty else { return }
        seen = known.union(fresh)
        printingUntil = Date().addingTimeInterval(PrintIn.duration)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard following else { return }
        withAnimation(.easeOut(duration: 0.35)) { proxy.scrollTo("printer", anchor: .bottom) }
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
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    ForEach(c.receipts) { r in
                        let fresh = seen.map { !$0.contains(r.id) } ?? false
                        let printing = fresh || (isNewest(r, in: c) && Date() < printingUntil)
                        Receipt(source: r, tornOff: !printing)
                            .modifier(PrintIn(active: fresh))
                    }
                }
                .padding(.horizontal, 12)
                .zIndex(1)
                // While a receipt prints, the printer rides up under it so the paper comes out of the slot.
                let printingNow = (seen.map { s in c.receipts.contains { !s.contains($0.id) } } ?? false) || Date() < printingUntil
                Printer(label: printerLabel(c))
                    .padding(.horizontal, -4)
                    .padding(.top, c.receipts.isEmpty ? 0 : (printingNow ? -19 : 12))
                    .animation(.easeOut(duration: 0.35), value: printingNow)
                    .id("printer")
            }
            .padding(.top, 2)
        }
    }

    private func isNewest(_ r: SourceItem, in c: CheckDetail) -> Bool { c.receipts.last?.id == r.id }

    private func printerLabel(_ c: CheckDetail) -> String {
        let n = c.receipts.count
        if c.phase == "answer" || c.phase == "done" { return "Writing the finding" }
        if c.status == "queued" { return "Waiting to start" }
        if Date() < printingUntil, n > 0 { return "Printing source \(n)" }
        if c.phase.isEmpty || c.phase == "claim" { return n == 0 ? "Getting ready to print" : "Looking for source \(n + 1)" }
        return "Looking for source \(n + 1)"
    }

    // MARK: Follow-ups

    @ViewBuilder private var thread: some View {
        ForEach(Array(asked.enumerated()), id: \.offset) { _, q in
            VStack(alignment: .leading, spacing: 6) {
                MonoLabel("You asked")
                Text(q).font(.geist(16, .medium)).foregroundStyle(Ink.text).lineSpacing(2)
                Text("Saved with this check. Limbo can't answer follow-ups yet, so nothing is checking it right now.")
                    .font(.geist(13.5))
                    .foregroundStyle(Ink.dim)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(20)
            .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
    }

    private var suggestions: [String] {
        (model.check?.keepAsking ?? []).filter { !asked.contains($0) }
    }

    private var followUpBar: some View {
        VStack(spacing: 8) {
            if askFocused && followUp.trimmingCharacters(in: .whitespaces).isEmpty && !suggestions.isEmpty {
                ForEach(suggestions.prefix(2), id: \.self) { q in
                    Button { send(q) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("KEEP ASKING").font(.mono(10.5)).tracking(1).foregroundStyle(Ink.muted)
                            Text(q).font(.geist(15)).foregroundStyle(Ink.text).multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Ink.page.opacity(0.6), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(.white.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $followUp, prompt: Text("Ask a follow-up\u{2026}").foregroundColor(Ink.dim))
                    .font(.geist(15))
                    .foregroundStyle(Ink.text)
                    .focused($askFocused)
                    .submitLabel(.send)
                    .onSubmit { send(followUp) }
                if !followUp.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button { send(followUp) } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Ink.page)
                            .frame(width: 40, height: 40)
                            .background(Ink.text, in: Circle())
                    }
                    .accessibilityLabel("Send")
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .frame(height: 52)
            .glass(26)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background {
            // fade the page out behind the bar so rows don't show through it
            LinearGradient(stops: [.init(color: Ink.page.opacity(0), location: 0),
                                   .init(color: Ink.page.opacity(0.92), location: 0.4),
                                   .init(color: Ink.page.opacity(0.97), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -24)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.2), value: askFocused)
    }

    private func send(_ text: String) {
        var q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        q = q.prefix(1).uppercased() + q.dropFirst()
        if !"?.!".contains(q.last!) { q += "?" }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        followUp = ""
        askFocused = false
        guard !asked.contains(q) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { asked.append(q) }
        FollowUps.save(checkID, asked)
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
    /// While it prints, the bottom edge is still in the printer: square, no shadow.
    var tornOff = true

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
            Text(source.quote)
                .font(.geist(14))
                .foregroundStyle(Ink.paperInk)
                .lineSpacing(1.5)
                .lineLimit(4)
            HStack(spacing: 8) {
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
                if !source.passage.isEmpty && !source.title.isEmpty {
                    Text(source.title)
                        .font(.geist(11.5))
                        .foregroundStyle(Color(hex: 0x6A6A72))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.white, Ink.paper], startPoint: .top, endPoint: .bottom))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: tornOff ? 6 : 0,
                                          bottomTrailingRadius: tornOff ? 6 : 0, topTrailingRadius: 6))
        .shadow(color: .black.opacity(tornOff ? 0.35 : 0), radius: 5, y: 2)
    }
}

/// Feeds a receipt out of the printer: it grows from its top edge down, like paper coming out of a slot.
struct PrintIn: ViewModifier {
    static let duration: TimeInterval = 2.6
    let active: Bool
    @State private var progress: CGFloat = 1
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { g in
                Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h }
            })
            .frame(height: height > 0 ? height * progress : nil, alignment: .top)
            .clipped()
            .onAppear {
                guard active else { return }
                progress = 0
                withAnimation(.linear(duration: PrintIn.duration)) { progress = 1 }
            }
    }
}

/// The printer the receipts come out of while a check runs.
struct Printer: View {
    let label: String
    @State private var blink = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Circle()
                .fill(Ink.lilac)
                .frame(width: 7, height: 7)
                .shadow(color: Ink.lilac, radius: 4)
                .opacity(blink ? 0.35 : 1)
                .padding(.bottom, 3)
            Text(label.uppercased())
                .font(.mono(11))
                .tracking(0.9)
                .foregroundStyle(Ink.dim)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: label)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(height: 54, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            // the slot
            Capsule()
                .fill(Color(hex: 0x050507))
                .overlay(Capsule().strokeBorder(.black.opacity(0.9), lineWidth: 1))
                .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.14)).frame(height: 1).offset(y: 1) }
                .frame(height: 5)
                .padding(.horizontal, 12)
                .padding(.top, 5)
        }
        .glass(18)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { blink = true }
        }
    }
}

/// Scrolling the page yourself stops it from jumping to each new receipt.
struct StopsFollowing: ViewModifier {
    @Binding var following: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { following = false }
            }
        } else {
            content
        }
    }
}

/// Follow-up questions, kept on this phone per check until the server can answer them.
enum FollowUps {
    static func load(_ id: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: "followups.\(id)") ?? []
    }

    static func save(_ id: String, _ qs: [String]) {
        UserDefaults.standard.set(qs, forKey: "followups.\(id)")
    }
}
