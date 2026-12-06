import SwiftUI
import UIKit

@MainActor
final class ChecksModel: ObservableObject {
    @Published var checks: [CheckSummary] = []
    @Published var loaded = false
    @Published var error: String?

    func load() async {
        do {
            let out = try await LimboAPI.get("/api/checks")
            checks = out["checks"].array.map(CheckSummary.init)
            error = nil
            for c in checks where c.running || Date().timeIntervalSince(c.created ?? .distantPast) < 20 * 60 { LiveCheck.sync(c) }
        } catch let e as APIError {
            if !e.signedOut { error = e.message }
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

/// The Checks page (Wrapped design, Round 6): live rows on top, done rows with each check's glow, a paste bar.
struct ChecksView: View {
    @EnvironmentObject private var session: Session
    @StateObject private var model = ChecksModel()
    @State private var path: [String] = []
    @State private var link = ""
    @State private var starting = false
    @State private var startError: String?
    @FocusState private var linkFocused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                background
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        header
                        content
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 20)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await reload() }
                .safeAreaInset(edge: .bottom, spacing: 0) { pasteBar }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                CheckView(checkID: id, open: { path.append($0) })
            }
        }
        .task {
            #if DEBUG
            if let id = Demo.arg("demoOpen") { path.append(id) }
            if Demo.arg("demoAdd") != nil { link = "https://www.tiktok.com/@demo/video/1"; linkFocused = true }
            #endif
            await reload()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: model.checks.contains(where: \.running) ? 5_000_000_000 : 30_000_000_000)
                await model.load()
            }
        }
    }

    private func reload() async {
        async let a: Void = model.load()
        async let b: Void = session.refresh()
        _ = await (a, b)
    }

    /// The latest check's glow, faint, behind the whole page.
    private var background: some View {
        ZStack {
            if let latest = model.checks.first(where: { $0.look.background != nil }) {
                CheckBackground(look: latest.look)
                    .opacity(0.45)
            }
            LinearGradient(colors: [Wrap.ink.opacity(0.2), Wrap.ink.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .background(Wrap.ink.ignoresSafeArea())
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Checks")
                    .font(.archivo(30, wide: true))
                    .foregroundStyle(Wrap.white)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    if !session.name.isEmpty { Text("Signed in as \(session.name)") }
                    if let left = session.checksLeft { Text("\(left) \(left == 1 ? "check" : "checks") left today") }
                    Button("Sign out", role: .destructive) { session.signOut() }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Wrap.white)
                        .frame(width: 40, height: 40)
                        .background(.white.opacity(0.1), in: Circle())
                }
                .accessibilityLabel("Settings")
            }
            .padding(.horizontal, 4)
            if let left = session.checksLeft, left <= 3 {
                Text(left == 0 ? "No checks left today. Everyone testing shares one daily limit." :
                        "\(left) \(left == 1 ? "check" : "checks") left today. Everyone testing shares one daily limit.")
                    .font(.geist(13))
                    .foregroundStyle(Color(hex: 0xFFD59A))
                    .padding(.horizontal, 4)
            }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder private var content: some View {
        if let error = model.error, model.checks.isEmpty {
            StateCard(label: "Couldn't load", title: "Your checks didn't load.", text: error, button: "Try again") {
                Task { await reload() }
            }
        } else if model.loaded && model.checks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                WrapLabel("Welcome")
                Text("Share a video to check it.").font(.archivo(24)).foregroundStyle(Wrap.white)
                Text("In TikTok, Instagram, YouTube or X, tap Share, then Limbo. Or paste a link below.")
                    .font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2)
            }
            .wrapCard(20)
        }
        ForEach(model.checks.filter(\.running)) { c in
            Button { path.append(c.id) } label: { LiveRow(check: c) }.buttonStyle(.plain)
        }
        ForEach(model.checks.filter { !$0.running }) { c in
            Button { path.append(c.id) } label: { DoneRow(check: c) }.buttonStyle(.plain)
        }
    }

    private var pasteBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let startError {
                Text(startError).font(.geist(13)).foregroundStyle(Color(hex: 0xFFAAA5)).padding(.horizontal, 8)
            }
            HStack(spacing: 8) {
                TextField("", text: $link, prompt: Text("Paste a link to check").foregroundColor(Wrap.label))
                    .font(.geist(15))
                    .foregroundStyle(Wrap.white)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($linkFocused)
                    .submitLabel(.go)
                    .onSubmit { Task { await start() } }
                    .onTapGesture {
                        if link.isEmpty, UIPasteboard.general.hasURLs, let s = UIPasteboard.general.url?.absoluteString { link = s }
                    }
                Button { Task { await start() } } label: {
                    Text(starting ? "Starting" : "Check")
                        .font(.geist(14, .semibold))
                        .foregroundStyle(Wrap.ink)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(Wrap.white.opacity(link.isEmpty ? 0.5 : 1), in: Capsule())
                }
                .disabled(link.isEmpty || starting)
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .frame(height: 46)
            .background(Wrap.toggle, in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .background {
            LinearGradient(stops: [.init(color: Wrap.ink.opacity(0), location: 0), .init(color: Wrap.ink.opacity(0.95), location: 0.5)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
    }

    private func start() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !starting else { return }
        starting = true
        startError = nil
        do {
            let out = try await LimboAPI.post("/api/check", ["url": url, "via": "app", "pipeline": "0.7"])
            link = ""
            linkFocused = false
            await reload()
            path.append(out["id"].string)
        } catch {
            startError = error.localizedDescription
        }
        starting = false
    }
}

/// A row's own glow: its background image, else the ink glow.
struct RowGlow: View {
    let look: CheckLook
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            InkGlow()
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .task(id: look.background) {
            guard let name = look.background, image == nil else { return }
            let im = await ImageCache.shared.image(look.checkID, name)
            withAnimation(.easeInOut(duration: 1.2)) { image = im }
        }
    }
}

/// A check that's still running: pulse, stage, timer, claim, bar, step.
struct LiveRow: View {
    let check: CheckSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PulseDot(color: check.look.accent)
                Text(check.status == "queued" ? "WAITING" : "CHECKING · \(CheckStage.name(check.stage).uppercased())")
                    .font(.mono(11, .medium)).tracking(1.1).foregroundStyle(Wrap.white)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(check.created ?? t.date)))
                    Text(String(format: "%d:%02d", s / 60, s % 60)).font(.mono(12)).monospacedDigit().foregroundStyle(Wrap.meta)
                }
            }
            Text(check.claim).font(.geist(14, .medium)).foregroundStyle(Wrap.white).lineLimit(2).multilineTextAlignment(.leading)
            WrapTrack(stage: check.stage, color: check.look.accent)
            if !check.step.isEmpty {
                Text(check.step).font(.geist(13)).foregroundStyle(Wrap.meta).lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RowGlow(look: check.look)
                Wrap.ink.opacity(0.62)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(check.look.accent.opacity(0.7), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// A finished check: who and where, the claim in one line, the answer in the check's accent, the part tally.
struct DoneRow: View {
    let check: CheckSummary

    private var tally: String {
        guard !check.parts.isEmpty else { return "" }
        var counts: [String: Int] = [:]
        var order: [String] = []
        for r in check.parts {
            let w = Wrap.result(r).0
            if counts[w] == nil { order.append(w) }
            counts[w, default: 0] += 1
        }
        let n = check.parts.count
        return "\(n) \(n == 1 ? "PART" : "PARTS") · " + order.map { "\(counts[$0]!) \($0)".uppercased() }.joined(separator: ", ")
    }

    private var answer: (String, Bool) {
        if check.failed { return ("Didn't finish", false) }
        if check.noClaim { return ("Nothing to check", false) }
        return check.result.isEmpty ? ("No answer", false) : (check.result, true)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverThumb(checkID: check.id, name: check.thumb, width: 22, height: 28, radius: 4)
            VStack(alignment: .leading, spacing: 5) {
                Text([handle(check.creator), Platform.name(check.platform)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.geist(12.5)).foregroundStyle(Wrap.meta).lineLimit(1)
                Text(check.claim).font(.geist(13.5)).foregroundStyle(Wrap.quote).lineLimit(1)
                let (text, real) = answer
                Text(text)
                    .font(real ? .archivo(18) : .geist(15, .medium))
                    .foregroundStyle(real ? check.look.accent : Wrap.label)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !tally.isEmpty {
                    Text(tally).font(.mono(10.5, .medium)).tracking(0.8).foregroundStyle(Wrap.label).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RowGlow(look: check.look)
                LinearGradient(stops: [.init(color: Wrap.ink.opacity(0.88), location: 0),
                                       .init(color: Wrap.ink.opacity(0.66), location: 0.6),
                                       .init(color: Wrap.ink.opacity(0.25), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.07), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
