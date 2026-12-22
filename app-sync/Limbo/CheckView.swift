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
            if c.running { Seen.remove([c.id]) }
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
/// Verdict and Evidence each keep their own scroll position.
struct CheckView: View {
    let checkID: String
    var open: (String) -> Void
    /// A fresh run takes this check's place, so Back never walks through the old one.
    var replace: ((String) -> Void)? = nil
    /// Back always lands on the Checks page.
    var home: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var model = CheckModel()
    @State private var side: CheckSide = .verdict
    @State private var source: SourceItem?
    @State private var busy = false
    @State private var sharing = false
    @State private var shareBundle: ShareBundle?
    @State private var shareError: String?
    @State private var startedOpen = false
    /// The verdict card is showing its back: the parts.
    /// How many times the verdict card has turned (it always turns the same way).
    @State private var cardTurns = 0
    @State private var cardSharing = false
    @State private var cardPicture: CardPicture?
    @State private var followUp = ""
    // The beats: ripples when a section finishes, and the finale before the verdict.
    @State private var rippleTick = 0
    @State private var rippleCount = 3
    @State private var pulse = 0
    /// We watched this check run, so it gets a finale when it finishes instead of a jump cut.
    @State private var watched = false
    @State private var revealed = false
    @State private var stageHidden = false
    @State private var risen = true
    @State private var pageSide: CheckSide? = .verdict
    @State private var faltered = false
    /// How far the evidence page has been pulled over, 0 to 1: the background morphs with it.
    @State private var evidenceShare: CGFloat = 0
    @State private var followups: [FollowUp] = []
    @State private var deck: ReaderDeck?
    @State private var openPart: PartFolder?
    @State private var results: SearchResults?
    @State private var searchBusy = false
    /// Words carried across when a field's suggestion switches sides.
    @State private var carryText: String?
    @State private var confirmStop = false
    /// The findings, one card at a time: the first time a finished check opens, or Replay.
    @State private var showReveal = false
    @EnvironmentObject private var session: Session
    @AppStorage("limbo.beta.flagging") private var flagging = true
    @State private var showFlag = false
    @FocusState private var askFocused: Bool

    private var look: CheckLook { model.check?.look ?? CheckLook(checkID: checkID, data: .null) }

    private func isNothing(_ c: CheckDetail) -> Bool {
        c.finished && !c.stopped && !c.couldntOpen && (!c.noClaim.isEmpty || (!c.foundClaim && c.status != "error"))
    }

    /// A finished 0.7 check: the Verdict/Evidence page.
    private var twoSided: Bool {
        guard let c = model.check, !holding else { return false }
        return c.finished && c.has07 && !c.stopped && !c.couldntOpen && !isNothing(c)
    }

    /// A finished check you watched stays behind the curtain until you tap See what it found.
    private var holding: Bool { watched && !revealed }
    private var checkingShown: Bool { (model.check?.running ?? false) || holding }
    private var evidenceOn: Bool {
        guard let c = model.check else { return false }
        return !c.sources.isEmpty || !c.settle.isEmpty
    }

    /// A finished check with findings to tap through.
    private func canReveal(_ c: CheckDetail) -> Bool {
        c.finished && c.has07 && !c.stopped && !c.couldntOpen && !isNothing(c)
    }

    private func finishReveal() {
        if let c = model.check { Seen.add([c.id]) }
        side = .verdict
        pageSide = .verdict
        revealed = true
        withAnimation(.easeInOut(duration: 0.45)) { showReveal = false }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func ripple(_ n: Int) {
        rippleCount = n
        rippleTick += 1
        pulse += 1
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.8)
    }

    /// Everything but the glow fades, the glow ripples, then the verdict rises into place.
    /// A check that stopped gets no celebration: the glow sinks and greys, and the note comes up quietly.
    private func finale() {
        let good = !(model.check?.stopped ?? false) && model.check?.status != "error"
        Task { @MainActor in
            withAnimation(.easeInOut(duration: 0.6)) { stageHidden = true }
            try? await Task.sleep(nanoseconds: 700_000_000)
            if good {
                ripple(4)
                try? await Task.sleep(nanoseconds: 2_200_000_000)
            } else {
                faltered = true
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                try? await Task.sleep(nanoseconds: 1_400_000_000)
            }
            risen = false
            revealed = true
            side = .verdict
            if good { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            withAnimation(.spring(response: 0.9, dampingFraction: 0.82)) {
                stageHidden = false
                risen = true
            }
        }
    }

    /// Verdict and Evidence sit side by side; you pull the other one over with your finger, like pages.
    /// The scroll view owns the drag, so a swipe that starts on a source never opens it.
    private func pager(_ c: CheckDetail) -> some View {
        GeometryReader { g in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    sideScroll(.verdict) { verdictSide(c) }.frame(width: g.size.width).id(CheckSide.verdict)
                    if evidenceOn {
                        sideScroll(.evidence) { evidenceSide(c) }.frame(width: g.size.width).id(CheckSide.evidence)
                            .background(GeometryReader { p in
                                Color.clear.preference(key: EvidenceOffset.self, value: p.frame(in: .named("pager")).minX)
                            })
                    }
                }
                .scrollTargetLayout()
            }
            .coordinateSpace(name: "pager")
            .scrollTargetBehavior(.paging)
            .onPreferenceChange(EvidenceOffset.self) { x in
                evidenceShare = max(0, min(1, 1 - x / max(g.size.width, 1)))
            }
            .scrollPosition(id: $pageSide)
            .scrollDisabled(askFocused)
        }
        .onChange(of: pageSide) { _, p in
            guard let p, p != side else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeInOut(duration: 0.35)) { side = p }
        }
        .onChange(of: side) { _, s in
            if pageSide != s { withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) { pageSide = s } }
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            CheckBackground(look: look, dim: checkingShown ? 0.25 : 0, pulse: pulse, mono: twoSided ? Double(evidenceShare) : 0,
                            faltered: faltered || (model.check.map { $0.finished && ($0.stopped || $0.status == "error") } ?? false))
            if twoSided { LedgerGrid().opacity(Double(evidenceShare)) }
            TopScrim()
            Group {
                if twoSided, let c = model.check {
                    pager(c)
                } else {
                    singleScroll
                }
            }
            .opacity(stageHidden ? 0 : 1)
            .offset(y: risen ? 0 : 90)
            .scaleEffect(risen ? 1 : 0.97)
            if let c = model.check, c.finished, twoSided || isNothing(c), !holding {
                bottomArea(c)
                    .opacity(stageHidden ? 0 : 1)
                    .offset(y: risen ? 0 : 40)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: side)
        .onChange(of: model.check?.running ?? false) { was, now in
            if now { watched = true }
            guard was && !now && watched, let c = model.check else { return }
            // Done: a good check waits behind the curtain for your tap; one that stopped says so now.
            if canReveal(c) { ripple(3); UINotificationFeedbackGenerator().notificationOccurred(.success) } else {
                Seen.add([c.id])  // no cards to tap through: the note itself is the answer
                finale()
            }
        }
        .overlay(alignment: .top) { topBar }
        .overlay {
            if showReveal, let c = model.check {
                RevealScreen(check: c, look: look, done: finishReveal).transition(.opacity)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .closesKeyboard(when: [source != nil, startedOpen, shareBundle != nil, cardPicture != nil, deck != nil,
                               showFlag, openPart != nil, showReveal, confirmStop])
        .task(id: checkID) { await loadFollowups() }
        .task(id: followups.contains { $0.status == "researching" }) {
            // A research round is running: check on it every few seconds until it's done.
            while !Task.isCancelled, followups.contains(where: { $0.status == "researching" }) {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await loadFollowups()
            }
        }
        .task(id: sourceQuery) { await searchSources() }
        .onChange(of: side) { _, _ in followUp = carryText ?? ""; carryText = nil }
        .task {
            await model.load(checkID)
            var demo = false
            #if DEBUG
            demo = Demo.on
            #endif
            if let c = model.check, c.finished {
                if canReveal(c), !Seen.has(c.id), !demo { showReveal = true } else { Seen.add([c.id]) }
            }
            #if DEBUG
            if Demo.arg("demoSide") == "evidence" { side = .evidence; pageSide = .evidence }
            if let ref = Demo.arg("demoSource") { source = model.check?.sources.first { $0.id == ref } }
            if Demo.arg("demoFocus") != nil { askFocused = true }
            #endif
            while !Task.isCancelled, model.check?.running ?? true {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await model.load(checkID)
            }
        }
        .confirmationDialog("Stop this check?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop it", role: .destructive) { Task { await stop() } }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("It stops at its next step and leaves your list. What it found so far isn't kept.")
        }
        .sheet(item: $source) { s in SourceSheet(source: s) }
        .sheet(isPresented: $startedOpen) {
            if let c = model.check { StartedSheet(check: c, openPost: { if let u = URL(string: c.url), !c.url.isEmpty { openURL(u) } }) }
        }
        .sheet(item: $shareBundle) { b in ShareSheet(items: b.items) }
        .sheet(item: $cardPicture) { p in CardShareSheet(card: p) }
        .task(id: model.check.map { $0.id + $0.status }) {
            // Get the card picture ready while the page is read, so Share this card is instant.
            if let c = model.check, c.status == "done" { _ = await CardCache.get(c.id) }
        }
        .sheet(item: $deck) { d in ReaderSheet(deck: d, highlight: look.track) }
        .sheet(isPresented: $showFlag) {
            if let c = model.check { FlagSheet(check: c, categories: session.flagCategories) }
        }
        .sheet(item: $openPart) { f in
            if let c = model.check { PartFileSheet(folder: f, check: c, highlight: look.track) }
        }
    }

    /// One side of a finished check, in its own scroll view so each keeps its place.
    private func sideScroll<Content: View>(_ s: CheckSide, @ViewBuilder _ content: () -> Content) -> some View {
        let on = side == s
        let body = content()
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let c = model.check { meta(c, claim: s == .evidence) }
                    body
                    // The end marker carries the room under the bottom bar, so scrolling to it keeps the last card in view.
                    Color.clear.frame(height: 96).id("end")
                }
                .padding(.horizontal, 16)
                .padding(.top, 76)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: followups.count) { _, _ in
                if on { withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("end", anchor: .bottom) } }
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
        .accessibilityHidden(!on)
    }

    private var singleScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                page
            }
            .padding(.horizontal, 16)
            .padding(.top, checkingShown ? 104 : 60)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let c = model.check {
                if checkingShown { StageBar(stage: c.running ? min(c.stage, 2) : 3, color: look.track) } else if isNothing(c) { Color.clear.frame(height: 72) }
            }
        }
    }

    @ViewBuilder private var page: some View {
        if let c = model.check {
            if checkingShown {
                CurtainScreen(check: c, ready: holding && canReveal(c)) {
                    withAnimation(.easeInOut(duration: 0.35)) { showReveal = true }
                }
            } else if c.couldntOpen {
                StateCard(label: "Couldn't open the post", title: "We can't see this post.",
                          text: "It may be private or deleted. If you can still watch it, try sharing it again, or send a screen recording.",
                          button: busy ? "Starting" : "Try again") { retry(c) }
                    .padding(.top, 40)
            } else if c.stopped {
                meta(c)
                StateCard(label: "Check stopped", title: "Something went wrong on our end.",
                          text: c.finishable ? "Nothing you did. The research is saved, so Finish can write the answer from it for about 5\u{00A2}."
                                             : "Nothing you did. What we found so far is saved. Running it again starts a fresh check.",
                          detail: c.error.isEmpty ? "" : (c.error.contains("usage limit") ? "What happened: Limbo hit its spending limit. Raise it, then run this again." : "What happened: \(c.error)"),
                          second: c.finishable ? "Run it again instead" : "", secondAction: c.finishable ? { retry(c) } : nil,
                          button: busy ? (c.finishable ? "Finishing" : "Starting") : (c.finishable ? "Finish it" : "Run it again")) {
                    if c.finishable { finish(c) } else { retry(c) }
                }
            } else if isNothing(c) {
                meta(c)
                nothingCard(c)
                keepAskingCard(["Think there's a fact in it we missed? Ask below."], tappable: false)
                thread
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
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if twoSided {
                    ZStack {
                        Text("VERDICT").opacity(1 - Double(evidenceShare))
                        Text("EVIDENCE").opacity(Double(evidenceShare))
                    }
                    .font(.mono(13, .medium)).tracking(1.4).foregroundStyle(Wrap.white)
                    .accessibilityAddTraits(.isHeader)
                }
            HStack {
                Button { if let home { home() } else { dismiss() } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                        Text("Checks").font(.geist(15, .medium))
                    }
                    .foregroundStyle(Wrap.white)
                    .padding(.leading, 12)
                    .padding(.trailing, 16)
                    .frame(height: 44)
                    .background(Wrap.toggle, in: Capsule())
                }
                Spacer()
                if let c = model.check, c.running {
                    ElapsedTimer(since: c.created)
                    Menu {
                        Button("Stop this check", systemImage: "stop.circle", role: .destructive) { confirmStop = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Wrap.white)
                            .frame(width: 44, height: 44)
                            .background(Wrap.toggle, in: Circle())
                    }
                    .accessibilityLabel("More")
                } else if twoSided, let c = model.check {
                    Menu {
                        Button("Share the full check", systemImage: "square.and.arrow.up") { Task { await share(c) } }
                        Button("Copy link", systemImage: "link") { Task { await share(c, copy: true) } }
                        if let u = URL(string: c.url), !c.url.isEmpty {
                            Button("Open the original post", systemImage: "arrow.up.right") { openURL(u) }
                        }
                        if c.canDigDeeper {
                            Button("Dig deeper", systemImage: "magnifyingglass") { digDeeper(c) }
                        }
                        if !c.parts.isEmpty {
                            Button("Replay the findings", systemImage: "play") { withAnimation(.easeInOut(duration: 0.35)) { showReveal = true } }
                        }
                        Button("Check again", systemImage: "arrow.clockwise") { retry(c) }
                        if session.beta && flagging {
                            Button("Flag something off", systemImage: "flag") { showFlag = true }
                        }
                        if session.rework {
                            Button("Make it a case study", systemImage: "flask") {
                                Task {
                                    if let r = try? await LimboAPI.post("/api/check/\(c.id)/case-study"), !r["id"].string.isEmpty {
                                        open(ReworkRoute.caseID(r["id"].string))
                                    }
                                }
                            }
                        }
                    } label: {
                        Group {
                            if sharing { ProgressView().tint(Wrap.white) } else { Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold)) }
                        }
                        .foregroundStyle(Wrap.white)
                        .frame(width: 44, height: 44)
                        .background(Wrap.toggle, in: Circle())
                    }
                    .accessibilityLabel("More")
                }
            }
            }
            // While it runs: what it's doing right now, always in view.
            if let c = model.check, c.running {
                NowLine(lines: nowLines(c), stage: c.stage)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 20)
        .background {
            LinearGradient(stops: [.init(color: Wrap.ink.opacity(0.96), location: 0),
                                   .init(color: Wrap.ink.opacity(0.92), location: 0.75),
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

    private func nowLines(_ c: CheckDetail) -> [String] {
        if c.status == "queued" { return ["Waiting for a free spot", "Next in line"] }
        // While it reads, name the page it has open, so sources don't seem to arrive out of nowhere.
        let phase = c.stage >= 2 ? "true" : "who"
        return NowWords.lines(c.step, reading: c.looking.last(where: { $0.phase == phase }))
    }

    private func stop() async {
        _ = try? await LimboAPI.post("/api/check/\(checkID)/cancel")
        LiveCheck.end(checkID)
        if let home { home() } else { dismiss() }
    }

    /// The full check: a link to its page (the web page for people without the app).
    private func share(_ c: CheckDetail, copy: Bool = false) async {
        sharing = true
        shareError = nil
        do {
            let out = try await LimboAPI.post("/api/check/\(c.id)/share")
            if let url = URL(string: out["url"].string) {
                if copy {
                    UIPasteboard.general.url = url
                    note("Link copied")
                } else {
                    shareBundle = ShareBundle(items: [url])
                }
            }
        } catch {
            note(error.localizedDescription)
        }
        sharing = false
    }

    /// Just the verdict card, as a picture. It's usually fetched already (see prepareCard), so this is instant.
    private func shareCard(_ c: CheckDetail) async {
        if let ready = CardCache.ready(c.id) { cardPicture = ready; return }
        guard !cardSharing else { return }
        cardSharing = true
        defer { cardSharing = false }
        if let got = await CardCache.get(c.id) { cardPicture = got } else { note("Couldn't make the card") }
    }

    private func note(_ text: String) {
        shareError = text
        Task { try? await Task.sleep(nanoseconds: 2_500_000_000); if shareError == text { shareError = nil } }
    }

    // MARK: Meta row

    private func meta(_ c: CheckDetail, claim: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // The picture and the creator open the post itself.
            Button {
                if let url = URL(string: c.url), !c.url.isEmpty { openURL(url) }
            } label: {
                HStack(spacing: 10) {
                    CoverThumb(checkID: c.id, name: c.thumb)
                    Text([handle(c.creator), Platform.name(c.platform), When.checked(c.created)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.geist(13))
                        .foregroundStyle(Wrap.meta)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Wrap.label)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the post")
            if claim && c.foundClaim {
                Text("\u{201C}\(c.claim)\u{201D}")
                    .font(.geist(16))
                    .foregroundStyle(Wrap.quote)
                    .lineSpacing(2)
                    .shadow(color: .black.opacity(0.5), radius: 6, y: 1)
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 16)
    }

    // MARK: Verdict side

    private func verdictSide(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VerdictCard(check: c, look: look, size: headlineSize(c.headline), turns: $cardTurns)
            // Follow this story (or its topic) beside Share this card.
            HStack(alignment: .top, spacing: 10) {
                FollowButton(check: c)
                Button { Task { await shareCard(c) } } label: {
                    HStack(spacing: 6) {
                        if cardSharing { ProgressView().tint(Wrap.ink).scaleEffect(0.8) } else { Image(systemName: "square.and.arrow.up").font(.system(size: 13, weight: .semibold)) }
                        Text("Share this card").font(.geist(14, .semibold))
                    }
                    .foregroundStyle(Wrap.ink)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(Wrap.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Save, copy or text a picture of this card")
            }
            .frame(maxWidth: .infinity)
            if !c.keepAsking.isEmpty { keepAskingCard(c.keepAsking.filter { q in !followups.contains { $0.question == q } }, tappable: true) }
            thread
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
        VStack(alignment: .leading, spacing: 14) {
            if !sourceQuery.isEmpty {
                SearchResultsView(results: results, busy: searchBusy, query: sourceQuery) { i in
                    if let r = results { deck = ReaderDeck(items: r.hits.map(\.source), start: i, partNames: partNames(c)) }
                }
            } else {
                CaseFile(check: c, found: followups.flatMap(\.found), openStarted: { startedOpen = true },
                         openPart: { openPart = $0 }, read: { deck = $0 }, glow: look.track)
            }
        }
    }

    /// Search the full text of every page this check read (the server forgives endings and small typos).
    private func searchSources() async {
        let q = sourceQuery
        guard !q.isEmpty else { results = nil; searchBusy = false; return }
        searchBusy = true
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        if let j = try? await LimboAPI.get("/api/check/\(checkID)/search?q=\(enc)"), let c = model.check, !Task.isCancelled {
            results = SearchResults(j, check: c)
        } else if !Task.isCancelled {
            results = nil
        }
        searchBusy = false
    }

    // MARK: Other endings

    private func nothingCard(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WrapLabel("What we found")
            Text(c.noClaim.lowercased().contains("opinion") ? "Nothing here to check. It's an opinion." : "Nothing here to check.")
                .font(.archivo(26))
                .foregroundStyle(look.verdict)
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
                .foregroundStyle(look.verdict)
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

    /// SOP 0.8: the full research on this check, starting from what the quick check found. Same check, same page.
    private func digDeeper(_ c: CheckDetail) {
        guard !busy else { return }
        Task {
            busy = true
            _ = try? await LimboAPI.post("/api/check/\(c.id)/deeper")
            await model.load(checkID)
            busy = false
            while !Task.isCancelled, model.check?.running ?? false {  // the page's own poll ended when the quick check did
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await model.load(checkID)
            }
        }
    }

    /// Writes the answer from the research a stopped check saved, then follows it until it's done.
    private func finish(_ c: CheckDetail) {
        guard !busy else { return }
        Task {
            busy = true
            if (try? await LimboAPI.post("/api/check/\(c.id)/finish")) != nil {
                faltered = false
                revealed = false
                await model.load(checkID)
                while !Task.isCancelled, model.check?.running ?? false {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    await model.load(checkID)
                }
            } else {
                note("Couldn't finish it. Try Run it again.")
            }
            busy = false
        }
    }

    private func retry(_ c: CheckDetail) {
        guard !busy else { return }  // one tap, one run
        Task {
            busy = true
            if let out = try? await LimboAPI.post("/api/check/\(c.id)/retry", ["pipeline": "quick"]) {
                let id = out["id"].string
                if !id.isEmpty { if let replace { replace(id) } else { open(id) } }
            }
            busy = false
        }
    }

    // MARK: Follow-ups

    @ViewBuilder private var thread: some View {
        ForEach(followups) { f in
            FollowUpCard(item: f, accent: look.accent,
                         openSource: { s in deck = ReaderDeck(items: f.cites, start: f.cites.firstIndex(of: s) ?? 0, partNames: model.check.map(partNames) ?? [:]) },
                         research: { Task { await research(f) } },
                         retry: { followups.removeAll { $0.id == f.id }; send(f.question) })
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
    }

    private func loadFollowups() async {
        guard let j = try? await LimboAPI.get("/api/check/\(checkID)/followups") else { return }
        var list = j["followups"].array.map { FollowUp($0) }
        // a failed try that was asked again later only shows once
        list = list.filter { f in f.status != "error" || !list.contains { $0.question == f.question && $0.status != "error" } }
        let waiting = followups.filter { $0.id.hasPrefix("local-") && !list.map(\.question).contains($0.question) }
        withAnimation(.easeInOut(duration: 0.3)) { followups = list + waiting }
    }

    private func ask(_ q: String) async {
        var out: FollowUp
        do {
            out = FollowUp(try await LimboAPI.post("/api/check/\(checkID)/followups", ["question": q]))
        } catch {
            out = FollowUp(asking: q)
            out.status = "error"
            out.error = (error as? APIError)?.message ?? "Couldn't reach Limbo."
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            if let i = followups.firstIndex(where: { $0.id == "local-" + q }) { followups[i] = out } else { followups.append(out) }
        }
        if out.status != "error" { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7) }
    }

    private func research(_ f: FollowUp) async {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        do {
            let out = FollowUp(try await LimboAPI.post("/api/check/\(checkID)/followups/\(f.id)/research"))
            if let i = followups.firstIndex(where: { $0.id == f.id }) { withAnimation { followups[i] = out } }
        } catch {
            note((error as? APIError)?.message ?? "Couldn't start the research.")
        }
    }

    /// Each field can do the other's job: a few words on Verdict can search the sources; a question on Evidence can be asked.
    private var crossSuggestion: (String, String)? {
        let t = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard askFocused, !t.isEmpty, twoSided else { return nil }
        let first = t.lowercased().split(separator: " ").first.map(String.init) ?? ""
        let asks = ["who", "what", "when", "where", "why", "how", "is", "are", "did", "does", "do", "was", "were", "can", "could",
                    "will", "would", "should", "has", "have", "which"]
        if side == .verdict {
            if evidenceOn && !t.contains("?") && !asks.contains(first) && t.split(separator: " ").count <= 4 {
                return ("magnifyingglass", "Search the sources for \u{201C}\(t)\u{201D}")
            }
        } else if t.hasSuffix("?") || (asks.contains(first) && t.split(separator: " ").count >= 3) {
            return ("arrow.up", "Ask this as a follow-up")
        }
        return nil
    }

    private func takeSuggestion() {
        let t = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        UISelectionFeedbackGenerator().selectionChanged()
        if side == .verdict {
            carryText = t
            askFocused = false
            withAnimation(.easeInOut(duration: 0.35)) { side = .evidence }
        } else {
            send(t)
        }
    }

    private func bottomArea(_ c: CheckDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let hint = crossSuggestion {
                Button(action: takeSuggestion) {
                    HStack(spacing: 8) {
                        Image(systemName: hint.0).font(.system(size: 12, weight: .bold))
                        Text(hint.1).font(.geist(14, .medium)).lineLimit(1)
                    }
                    .foregroundStyle(Wrap.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(Wrap.toggle, in: Capsule())
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        HStack(spacing: 10) {
            if !askFocused {
                SideToggle(side: $side, evidenceOn: twoSided && evidenceOn)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                TextField("", text: $followUp, prompt: Text(side == .evidence ? "Search the sources" : "Ask a follow-up").foregroundColor(Wrap.label))
                    .font(.geist(15))
                    .foregroundStyle(Wrap.white)
                    .focused($askFocused)
                    .submitLabel(side == .evidence ? .search : .send)
                    .onSubmit { submit() }
                if side == .evidence && !followUp.isEmpty {
                    Button { followUp = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(Wrap.label)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the search")
                }
                Button { submit() } label: {
                    Image(systemName: side == .evidence ? "magnifyingglass" : "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Wrap.ink)
                        .frame(width: 32, height: 32)
                        .background(look.accent, in: Circle())
                }
                .opacity(followUp.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
                .accessibilityLabel(side == .evidence ? "Search" : "Send")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 44)
            .background(Wrap.toggle, in: Capsule())
            .contentShape(Capsule())
            .pullDownClosesKeyboard($askFocused)
        }
        }
        .animation(.easeInOut(duration: 0.2), value: crossSuggestion?.1)
        .padding(.horizontal, 14)
        .padding(.top, 22)
        .padding(.bottom, 8)
        .background {
            LinearGradient(stops: [.init(color: Color(hex: 0x0C0B0F).opacity(0), location: 0),
                                   .init(color: Color(hex: 0x0C0B0F).opacity(0.97), location: 0.3)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: askFocused)
    }

    /// On Evidence the field searches every page this check read, as you type; on Verdict it asks a follow-up.
    private var sourceQuery: String { side == .evidence ? followUp.trimmingCharacters(in: .whitespacesAndNewlines) : "" }

    private func submit() {
        if side == .evidence { askFocused = false } else { send(followUp) }
    }

    private func send(_ text: String) {
        var q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        q = q.prefix(1).uppercased() + q.dropFirst()
        if !"?.!".contains(q.last!) { q += "?" }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        followUp = ""
        askFocused = false
        withAnimation(.easeInOut(duration: 0.3)) { side = .verdict }
        guard !followups.contains(where: { $0.question.lowercased() == q.lowercased() && $0.status != "error" }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { followups.append(FollowUp(asking: q)) }
        Task { await ask(q) }
    }
}

/// A creator's @name. A bare number (some lookups return the account id) is not a name, so it's left out.
func handle(_ creator: String) -> String {
    let t = creator.trimmingCharacters(in: .whitespaces)
    let bare = t.hasPrefix("@") ? String(t.dropFirst()) : t
    if bare.isEmpty || bare.allSatisfy(\.isNumber) { return "" }
    return "@" + bare
}

/// What the checker is doing right now, pinned under the top bar while it runs.
struct NowLine: View {
    let lines: [String]
    let stage: Int
    /// When this step's lines began: each line shows once, in order, and the last one stays.
    @State private var since = Date()
    private let each: TimeInterval = 4.5

    var body: some View {
        HStack(spacing: 10) {
            PulseDot()
            TimelineView(.periodic(from: .now, by: 1)) { t in
                let i = min(Int(t.date.timeIntervalSince(since) / each), max(lines.count - 1, 0))
                let text = lines.isEmpty ? "" : lines[max(i, 0)]
                Text(text)
                    .font(.geist(14, .medium))
                    .foregroundStyle(Wrap.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.4), value: text)
            }
            Text("Phase \(min(stage, 2) + 1)").font(.mono(11, .medium)).foregroundStyle(Wrap.label).fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.black.opacity(0.5), in: Capsule())
        .onChange(of: lines) { old, new in
            // a new step starts its lines from the top; a page being read just slots in
            if old.last != new.last { since = Date() }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Where it started" on the Evidence side: one line, and a link. Tap it for a pop-up with the trail
/// and the source it started from, and a way to open that source.
struct StartedCard: View {
    let check: CheckDetail
    var open: () -> Void

    var body: some View {
        let line = check.started.isEmpty ? check.who : check.started
        if !line.isEmpty {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        WrapLabel("Where it started")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Wrap.label)
                    }
                    Text(line).font(.archivo(18)).foregroundStyle(Wrap.white)
                        .lineLimit(check.started.isEmpty ? 3 : nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .wrapCard()
            .accessibilityHint("Shows where it started, with a link to the source")
        }
    }
}

/// The verdict as a card with two sides. The front looks like the share card: the claim at the top,
/// the answer at the bottom, on the check's own picture. Tap it to flip: the back is each part and its answer.
struct VerdictCard: View {
    let check: CheckDetail
    let look: CheckLook
    let size: CGFloat
    /// Each tap turns it another half turn, always the same way. Odd: the parts face you.
    @Binding var turns: Int
    private var flipped: Bool { turns % 2 == 1 }

    static func flip(_ turns: Binding<Int>) {
        let haptic = UIImpactFeedbackGenerator(style: .soft)
        haptic.prepare()
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        withAnimation(.easeInOut(duration: 0.55)) { turns.wrappedValue += 1 }
        // a soft knock as the edge passes, so the turn has weight
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) { haptic.impactOccurred(intensity: 0.9) }
    }

    var body: some View {
        // both faces take the taller one's height, so the card keeps its size as it turns
        EqualHeight(minHeight: 440) {
            back.modifier(FlipFace(angle: Double(turns) * 180 - 180))
            front.modifier(FlipFace(angle: Double(turns) * 180))
        }
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .onTapGesture { if !check.parts.isEmpty { VerdictCard.flip($turns) } }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: flipped ? "See the verdict" : "See the parts") { VerdictCard.flip($turns) }
    }

    private var front: some View {
        VStack(alignment: .leading, spacing: 0) {
            WrapLabel(handle(check.creator).isEmpty ? "The claim" : handle(check.creator))
            Text("\u{201C}\(check.claim)\u{201D}")
                .font(.geist(17))
                .foregroundStyle(Wrap.quote)
                .lineSpacing(2)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 28)
            HStack(spacing: 8) {
                WrapLabel("Is it true?")
                if !check.trick.isEmpty {  // the trick behind the claim (SOP 0.8)
                    Text(check.trick.uppercased())
                        .font(.mono(10.5, .medium)).tracking(1.1)
                        .foregroundStyle(look.verdict)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay(Capsule().stroke(look.verdict.opacity(0.7), lineWidth: 1))
                        .accessibilityLabel("The trick: \(check.trick)")
                }
            }
            Text(check.headline)
                .font(.archivo(size))
                .foregroundStyle(look.verdict)
                .padding(.top, 10)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Text("LIMBO").font(.mono(11, .medium)).tracking(1.6).foregroundStyle(Wrap.label)
                Spacer()
                if !check.parts.isEmpty {
                    Text("Tap to see the parts").font(.geist(12.5)).foregroundStyle(Wrap.label)
                }
            }
            .padding(.top, 18)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // See-through: the check's own glow shows behind it. A soft scrim keeps the words readable.
            LinearGradient(stops: [.init(color: .black.opacity(0.38), location: 0),
                                   .init(color: .black.opacity(0.10), location: 0.45),
                                   .init(color: .black.opacity(0.42), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    private var back: some View {
        VStack(alignment: .leading, spacing: 0) {
            WrapLabel(check.parts.count == 1 ? "The part we checked" : "The \(check.parts.count) parts we checked")
                .padding(.bottom, 12)
            ForEach(check.parts) { p in PartRow(part: p) }
            Spacer(minLength: 0)
            HStack {
                Text("LIMBO").font(.mono(11, .medium)).tracking(1.6).foregroundStyle(Wrap.label)
                Spacer()
                Text("Tap for the verdict").font(.geist(12.5)).foregroundStyle(Wrap.label)
            }
            .padding(.top, 6)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color(hex: 0x141218).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }
}

/// Lays its views on top of each other, all at the tallest one's height.
struct EqualHeight: Layout {
    var minHeight: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 360
        let h = subviews.map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }.max() ?? 0
        return CGSize(width: w, height: max(h, minHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews { v.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// One face of a flipping card. It shows only while it faces you, and the switch happens at the edge, mid-turn.
struct FlipFace: ViewModifier, Animatable {
    var angle: Double
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let facing = cos(angle * .pi / 180) > 0.0001
        content
            .opacity(facing ? 1 : 0)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .allowsHitTesting(facing)
            .accessibilityHidden(!facing)
    }
}

/// The check's still picture for a card, else the neutral ink glow.
struct CardBackdrop: View {
    let look: CheckLook
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            InkGlow()
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            }
        }
        .clipped()
        .task(id: look.background) {
            guard image == nil, let name = look.background ?? look.cover else { return }
            let im = await ImageCache.shared.image(look.checkID, name)
            withAnimation(.easeInOut(duration: 0.6)) { image = im }
        }
    }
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

/// A settling document: its name and status. Tap for what it would show, who holds it and how to get it.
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
                if open {
                    VStack(alignment: .leading, spacing: 4) {
                        if !doc.wouldShow.isEmpty { Text(doc.wouldShow).font(.geist(14)).foregroundStyle(Wrap.body) }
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

/// Verdict / Evidence. Always the same width: the white pill slides to the side you're on and shows its icon,
/// the other side shows its word.
struct SideToggle: View {
    @Binding var side: CheckSide
    var evidenceOn = true
    @Namespace private var ns
    private let segment: CGFloat = 80

    var body: some View {
        HStack(spacing: 0) {
            item(.verdict, icon: "checkmark", word: "Verdict")
            item(.evidence, icon: "doc.text", word: "Evidence")
        }
        .padding(3)
        .background(Wrap.toggle, in: Capsule())
        .fixedSize()
    }

    private func item(_ s: CheckSide, icon: String, word: String) -> some View {
        let on = side == s
        let off = s == .evidence && !evidenceOn
        return Button {
            guard !on else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { side = s }
        } label: {
            ZStack {
                if on {
                    Capsule().fill(Wrap.white).matchedGeometryEffect(id: "pill", in: ns)
                }
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Wrap.ink)
                    .opacity(on ? 1 : 0)
                    .scaleEffect(on ? 1 : 0.6)
                Text(word)
                    .font(.geist(14, .semibold))
                    .foregroundStyle(off ? Wrap.off : Wrap.meta)
                    .opacity(on ? 0 : 1)
            }
            .frame(width: segment, height: 38)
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
    var detail = ""
    /// A quieter second choice under the button.
    var second = ""
    var secondAction: (() -> Void)? = nil
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel(label)
            Text(title).font(.archivo(24)).foregroundStyle(Wrap.white).fixedSize(horizontal: false, vertical: true)
            Text(text).font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2)
            if !detail.isEmpty {
                Text(detail).font(.geist(13)).foregroundStyle(Wrap.label).lineLimit(4)
            }
            PillButton(title: button, action: action).padding(.top, 4)
            if !second.isEmpty, let secondAction {
                Button(second, action: secondAction).font(.geist(14, .medium)).foregroundStyle(Wrap.meta)
            }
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
                .background(Wrap.toggle, in: Capsule())
        }
        .accessibilityLabel("Time so far")
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// What a share sheet sends: a link, or a picture and a link.
struct ShareBundle: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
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


/// Where the evidence page sits in the pager, so the background can morph as you pull it over.
private struct EvidenceOffset: PreferenceKey {
    static var defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}
