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

/// The Checks page: one timeline with date labels, a filter menu, a paste bar.
struct ChecksView: View {
    @EnvironmentObject private var session: Session
    @StateObject private var model = ChecksModel()
    @State private var path: [String] = []
    @State private var link = ""
    @State private var starting = false
    @State private var startError: String?
    @FocusState private var linkFocused: Bool
    @State private var pendingDelete: CheckSummary?
    @State private var shareURL: URL?
    // The filter menu
    @State private var topicFilter: String?
    @State private var dateFilter: DateFilter = .all
    @State private var resultFilter: String?
    /// Home, Checks or Documents, from the nav under the search field.
    @State private var page: LimboPage = .checks
    @State private var pageChosen = false
    @State private var deck: ReaderDeck?
    /// How far you've pulled the search bar down while typing (let go far enough and the keyboard goes away).
    @State private var barPull: CGFloat = 0

    enum DateFilter: String, CaseIterable, Identifiable {
        case all = "Any time", today = "Today", week = "Past week", month = "Past month"
        var id: String { rawValue }
    }
    static let resultChoices: [(String, String)] = [("contradicted", "Has a part that's not true"), ("documented", "Has a confirmed part"),
                                                    ("unsettled", "Has a part not settled"), ("reported_only", "Has a part only reported")]

    /// The one field both searches your checks and starts a new one: a link checks, words search.
    private var query: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isLink: Bool {
        let q = query.lowercased()
        return !q.contains(" ") && (q.hasPrefix("http") || q.hasPrefix("www.") ||
            ["tiktok.com", "instagram.com", "youtube.com", "youtu.be", "x.com", "twitter.com"].contains { q.contains($0) })
    }
    private var searching: Bool { !query.isEmpty && !isLink }
    private var filtering: Bool { topicFilter != nil || dateFilter != .all || resultFilter != nil }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                background
                switch page {
                case .home:
                    HomePage(checks: model.checks, open: { path.append($0) },
                             showTopic: { t in topicFilter = t; page = .checks })
                case .account:
                    AccountPage(open: { path.append($0) })
                case .documents:
                    DocumentsPage(query: searching ? query : "", open: { path.append($0) }, read: { deck = $0 })
                case .checks:
                    VStack(alignment: .leading, spacing: 0) {
                        header.padding(.horizontal, 14).padding(.top, 6)
                        timelineList
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { pasteBar }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if id == ReworkRoute.hub {
                    ReworkHub(open: { path.append($0) })
                } else if let caseID = ReworkRoute.parse(id) {
                    ReworkCaseView(caseID: caseID, open: { path.append($0) })
                } else {
                // .id: a new check in the same spot is a new page, not the old one kept on screen
                CheckView(checkID: id, open: { path.append($0) },
                          replace: { new in
                              // The fresh run takes the old one's place, so Back skips it.
                              if path.isEmpty { path = [new] } else { path[path.count - 1] = new }
                              Task { await model.load() }
                          },
                          home: { path.removeAll(); Task { await model.load() } })
                .id(id)
                }
            }
            .confirmationDialog("Delete this check?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { c in
                Button("Delete", role: .destructive) { Task { await remove(c) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("It's gone for good. This can't be undone.")
            }
            .sheet(item: $deck) { d in ReaderSheet(deck: d, highlight: Wrap.purple) }
            .onChange(of: link) { _, _ in if (page == .home || page == .account) && searching { page = .checks } }
            .onChange(of: model.loaded) { _, loaded in
                // Home is the start page once you've checked enough videos (Beta).
                if loaded && !pageChosen { pageChosen = true; if HomePage.ready(model.checks) { page = .home } }
            }
            .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { if $0 == nil { shareURL = nil } })) { item in
                ShareSheet(items: [item.url])
            }
        }
        .onOpenURL { url in Task { await openLink(url) } }
        .task {
            #if DEBUG
            if let id = Demo.arg("demoOpen") { path.append(id) }
            if let p = Demo.arg("demoPage"), let lp = LimboPage(rawValue: p) { page = lp; pageChosen = true }
            if Demo.arg("demoAdd") != nil { link = "https://www.tiktok.com/@demo/video/1"; linkFocused = true }
            #endif
            await reload()
            Seen.seedOnce(model.checks.filter { !$0.running }.map(\.id))
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: model.checks.contains(where: \.running) ? 5_000_000_000 : 30_000_000_000)
                await model.load()
            }
        }
    }

    private func share(_ c: CheckSummary) async {
        do {
            let out = try await LimboAPI.post("/api/check/\(c.id)/share")
            shareURL = URL(string: out["url"].string)
        } catch {
            flash(error.localizedDescription)
        }
    }

    private func remove(_ c: CheckSummary) async {
        withAnimation(.easeOut(duration: 0.25)) { model.checks.removeAll { $0.id == c.id } }
        do {
            _ = try await LimboAPI.remove("/api/check/\(c.id)")
        } catch {
            flash(error.localizedDescription)
            await model.load()
        }
    }

    private func flash(_ text: String) {
        startError = text
        Task { try? await Task.sleep(nanoseconds: 4_000_000_000); if startError == text { startError = nil } }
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
                    .allowsHitTesting(false)
            }
            LinearGradient(colors: [Wrap.ink.opacity(0.2), Wrap.ink.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .background(Wrap.ink.ignoresSafeArea())
        .allowsHitTesting(false)
    }

    private func circle(_ icon: String, on: Bool = false) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(on ? Wrap.ink : Wrap.white)
            .frame(width: 40, height: 40)
            .background(on ? Wrap.white : Wrap.toggle, in: Circle())
    }

    private var topicsHere: [String] {
        Array(Set(model.checks.map(\.topic))).sorted { a, b in a == "Other" ? false : (b == "Other" ? true : a < b) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Checks")
                    .font(.archivo(30, wide: true))
                    .foregroundStyle(Wrap.white)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Picker("Topic", selection: $topicFilter) {
                        Text("All topics").tag(String?.none)
                        ForEach(topicsHere, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    .pickerStyle(.menu)
                    Picker("When", selection: $dateFilter) {
                        ForEach(DateFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("Result", selection: $resultFilter) {
                        Text("Any result").tag(String?.none)
                        ForEach(ChecksView.resultChoices, id: \.0) { Text($0.1).tag(String?.some($0.0)) }
                    }
                    .pickerStyle(.menu)
                    if filtering {
                        Button("Clear filters", systemImage: "xmark") { clearFilters() }
                    }
                } label: {
                    circle(filtering ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease", on: filtering)
                }
                .accessibilityLabel("Filter")
            }
            .padding(.horizontal, 4)
            if filtering {
                HStack(spacing: 8) {
                    Text([topicFilter, dateFilter == .all ? nil : dateFilter.rawValue,
                          resultFilter.flatMap { r in ChecksView.resultChoices.first { $0.0 == r }?.1 }].compactMap { $0 }.joined(separator: " · "))
                        .font(.geist(13, .medium)).foregroundStyle(Wrap.meta).lineLimit(1)
                    Button("Clear") { clearFilters() }
                        .font(.geist(13, .semibold)).foregroundStyle(Wrap.white)
                }
                .padding(.horizontal, 6)
            }
            if let left = session.checksLeft, left <= 3 {
                Text(left == 0 ? "No checks left today. Everyone testing shares one daily limit." :
                        "\(left) \(left == 1 ? "check" : "checks") left today. Everyone testing shares one daily limit.")
                    .font(.geist(13))
                    .foregroundStyle(Color(hex: 0xFFD59A))
                    .padding(.horizontal, 4)
            }
        }
        .padding(.bottom, 8)
    }

    private func clearFilters() {
        withAnimation(.easeInOut(duration: 0.2)) { topicFilter = nil; dateFilter = .all; resultFilter = nil }
    }

    private func passes(_ c: CheckSummary) -> Bool {
        if let t = topicFilter, c.topic != t { return false }
        if let r = resultFilter, !c.parts.contains(r) { return false }
        let d = c.created ?? .distantPast
        let cal = Calendar.current
        switch dateFilter {
        case .all: break
        case .today: if !cal.isDateInToday(d) { return false }
        case .week: if d < cal.date(byAdding: .day, value: -7, to: Date())! { return false }
        case .month: if d < cal.date(byAdding: .month, value: -1, to: Date())! { return false }
        }
        if searching && !matches(c) { return false }
        return true
    }

    private func matches(_ c: CheckSummary) -> Bool { score(c) > 0 }

    /// How well a check matches the search: the title counts most, then the answer and the claim.
    private func score(_ c: CheckSummary) -> Double {
        Search.score([(c.title, 3), (c.result, 2), (c.claim, 2), (handle(c.creator) + " " + c.creator, 1.5), (c.topic, 1.5),
                      (Platform.name(c.platform), 1), (c.parts.map { Wrap.result($0).0 }.joined(separator: " "), 1)], query)
    }

    /// Today, Yesterday, 3 days ago, A week ago, 2 weeks ago, then the month ("November", "Jan 2026").
    /// limbo://s/<token> (the link in an Instagram answer) opens that check.
    private func openLink(_ url: URL) async {
        guard url.scheme == "limbo", url.host == "s", let token = url.pathComponents.last, token != "/" else { return }
        guard let out = try? await LimboAPI.get("/api/app/share/\(token)") else { return }
        let id = out["id"].string
        guard !id.isEmpty else { return }
        page = .checks
        path = [id]
    }

    static func dayLabel(_ d: Date?) -> String {
        guard let d else { return "Earlier" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
        if days < 7 { return "\(days) days ago" }
        if days < 14 { return "A week ago" }
        if days < 28 { return "\(days / 7) weeks ago" }
        let f = DateFormatter()
        f.dateFormat = cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "MMMM" : "MMM yyyy"
        return f.string(from: d)
    }

    /// The main view: every check in order, with date labels between the days.
    private var timelineList: some View {
        let running = model.checks.filter { $0.running && passes($0) }
        let done = model.checks.filter { !$0.running && passes($0) }
        var groups: [(String, [CheckSummary])] = []
        if searching && !done.isEmpty {
            // a search ranks by how well each check matches, not by day
            let ranked = done.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }.map { $0.0 }
            groups = [(ranked.count == 1 ? "1 match" : "\(ranked.count) matches", ranked)]
        } else {
        for c in done {
            let label = ChecksView.dayLabel(c.created)
            if groups.last?.0 == label { groups[groups.count - 1].1.append(c) } else { groups.append((label, [c])) }
        }
        }
        return List {
            if let error = model.error, model.checks.isEmpty {
                StateCard(label: "Couldn't load", title: "Your checks didn't load.", text: error, button: "Try again") {
                    Task { await reload() }
                }
                .plainRow()
            } else if model.loaded && model.checks.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    WrapLabel("Welcome")
                    Text("Share a video to check it.").font(.archivo(24)).foregroundStyle(Wrap.white)
                    Text("In TikTok, Instagram, YouTube or X, tap Share, then Limbo. Or paste a link below.")
                        .font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2)
                }
                .wrapCard(20)
                .plainRow()
            } else if (searching || filtering) && done.isEmpty && running.isEmpty {
                Text(searching ? "Nothing matches \u{201C}\(query)\u{201D}" : "No checks match these filters")
                    .font(.geist(15)).foregroundStyle(Wrap.meta).padding(.top, 20).plainRow()
            }
            ForEach(running) { c in
                Button { path.append(c.id) } label: { LiveRow(check: c) }.buttonStyle(.plain).plainRow()
            }
            ForEach(groups, id: \.0) { g in
                WrapLabel(g.0).padding(.horizontal, 6).padding(.top, 14).padding(.bottom, 2).plainRow()
                ForEach(g.1) { c in cardRow(c) }
            }
            Color.clear.frame(height: 20).plainRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await reload() }
    }

    /// A card in the timeline: tap to open; swipe right to share, left to delete (the system's own swipe,
    /// so a swipe never opens the check); press and hold for the same two.
    private func cardRow(_ c: CheckSummary) -> some View {
        Button { path.append(c.id) } label: { CheckCard(check: c) }
            .buttonStyle(.plain)
            .plainRow()
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { Task { await share(c) } } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .tint(Color(hex: 0x5B4A86))
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button { pendingDelete = c } label: { Label("Delete", systemImage: "trash") }
                    .tint(Color(hex: 0xC2453D))
            }
            .contextMenu { cardMenu(c) }
    }

    @ViewBuilder private func cardMenu(_ c: CheckSummary) -> some View {
        Button("Share", systemImage: "square.and.arrow.up") { Task { await share(c) } }
        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = c }
    }

    private var pasteBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let startError {
                Text(startError).font(.geist(13)).foregroundStyle(Color(hex: 0xFFAAA5)).padding(.horizontal, 8)
            }
            HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isLink ? "link" : "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Wrap.label)
                TextField("", text: $link, prompt: Text(page == .documents ? "Search documents, or start a check" : "Search, or start a check").foregroundColor(Wrap.label))
                    .font(.geist(15))
                    .foregroundStyle(Wrap.white)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($linkFocused)
                    .submitLabel(isLink ? .go : .search)
                    .onSubmit { if isLink { Task { await start() } } }
                    .onTapGesture {
                        if link.isEmpty, UIPasteboard.general.hasURLs, let s = UIPasteboard.general.url?.absoluteString { link = s }
                    }
                if isLink {
                    Button { Task { await start() } } label: {
                        Text(starting ? "Starting" : "Check")
                            .font(.geist(14, .semibold))
                            .foregroundStyle(Wrap.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Wrap.white, in: Capsule())
                    }
                    .disabled(starting)
                    .transition(.opacity)
                } else if !link.isEmpty {
                    Button { link = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(Wrap.label)
                            .frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 46)
            .animation(.easeOut(duration: 0.2), value: isLink)
            .background(Wrap.toggle, in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { linkFocused = true }
            if link.isEmpty {
                PasteControl { text in
                    link = text
                    if isLink { Task { await start() } }
                }
                .frame(width: 46, height: 46)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                .accessibilityLabel("Paste a link and check it")
            }
            }
            // The nav stays at the bottom of the screen: while typing, the keyboard covers it (it doesn't ride up).
            // Full width (out past the bar's side padding), so a tap at the screen's edge still lands on Home or Account.
            if !linkFocused { PageNav(page: $page).padding(.horizontal, -24).transition(.opacity) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: link.isEmpty)
        .animation(.easeOut(duration: 0.15), value: linkFocused)
        .padding(.horizontal, 24)
        .padding(.top, 30)
        .padding(.bottom, 4)
        // A near miss just above the field keeps the keyboard up instead of closing the search.
        // It's a strip above the field, not a gesture on the whole bar: a gesture there swallowed the paste button's taps.
        .overlay(alignment: .top) {
            Color.clear.frame(height: 30).contentShape(Rectangle())
                .onTapGesture { if linkFocused || !link.isEmpty { linkFocused = true } }
        }
        .background {
            LinearGradient(stops: [.init(color: Wrap.ink.opacity(0), location: 0), .init(color: Wrap.ink.opacity(0.95), location: 0.5)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
        // No gaps: a tap anywhere on the bar (beside the nav icons, between the field and the nav, or down by the
        // home indicator) stays on the bar instead of falling through to the check row scrolled underneath.
        .background {
            Color.black.opacity(0.001)
                .padding(.top, 30)
                .ignoresSafeArea(edges: .bottom)
        }
        // While typing, pull the bar down to put it (and the keyboard) away. It follows your finger a little, then drops.
        // A drag, not a tap, and simultaneous, so the field and the paste button still get their taps.
        .offset(y: barPull)
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .onChanged { v in
                guard linkFocused, v.translation.height > 0, v.translation.height > abs(v.translation.width) else { return }
                barPull = v.translation.height * 0.5
            }
            .onEnded { v in
                if linkFocused && (v.translation.height > 40 || v.predictedEndTranslation.height > 140) { linkFocused = false }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { barPull = 0 }
            })
    }

    private func start() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !starting else { return }
        starting = true
        startError = nil
        do {
            let out = try await LimboAPI.post("/api/check", ["url": url, "via": "app", "pipeline": "quick"])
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

extension View {
    /// A row of the timeline list: no separator, no row background, the page's own spacing.
    func plainRow() -> some View {
        self.listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
    }
}

/// Dark glass with grain, like the cards inside a check: mostly ink, the page's glow just showing through.
struct GrainGlass<S: Shape>: View {
    let shape: S
    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial).opacity(0.5)
            shape.fill(Wrap.ink.opacity(0.62))
            Image(uiImage: Grain.image).resizable(resizingMode: .tile)
                .opacity(0.14).blendMode(.overlay)
                .clipShape(shape)
        }
        .environment(\.colorScheme, .dark)
    }
}

enum Grain {
    /// A small tile of gray noise, made once.
    static let image: UIImage = {
        let n = 96
        var px = [UInt8](repeating: 0, count: n * n)
        var x: UInt32 = 2_463_534_242
        for i in 0..<px.count {
            x ^= x << 13; x ^= x >> 17; x ^= x << 5
            px[i] = UInt8(96 + Int(x % 64))
        }
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let cg = ctx.makeImage() else { return UIImage() }
        return UIImage(cgImage: cg, scale: 2, orientation: .up)
    }()
}

/// A check that's still running: pulse, stage, timer, claim, bar, step.
struct LiveRow: View {
    let check: CheckSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PulseDot(color: check.look.accent)
                Text(check.status == "queued" ? "WAITING" : "CHECKING · PHASE \(min(check.stage, 2) + 1)")
                    .font(.mono(11, .medium)).tracking(1.1).foregroundStyle(Wrap.white)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(check.created ?? t.date)))
                    Text(String(format: "%d:%02d", s / 60, s % 60)).font(.mono(12)).monospacedDigit().foregroundStyle(Wrap.meta)
                }
            }
            Text(check.title.isEmpty ? check.claim : check.title)
                .font(.geist(15, .medium)).foregroundStyle(Wrap.white).lineLimit(2).multilineTextAlignment(.leading)
            WrapTrack(stage: check.stage, color: check.look.accent)
            if !check.step.isEmpty {
                Text(check.step).font(.geist(13)).foregroundStyle(Wrap.meta).lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GrainGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(check.look.accent.opacity(0.6), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A finished check at a glance: what it's about, the answer in two lines, and whose post it was.
struct CheckCard: View {
    let check: CheckSummary
    @AppStorage(Seen.key) private var seen = ""
    /// A finished answer you haven't opened yet glows, like unread mail.
    private var unread: Bool { !check.running && !check.failed && !Seen.has(check.id, in: seen) }

    private var when: String {
        guard let d = check.created else { return "" }
        if Calendar.current.isDateInToday(d) { return When.time(d) }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        return When.short(d)
    }

    /// One preview for every row (Skye, Dec 14): the claim, fastest for recall. A check with no claim says why.
    private var preview: String {
        if check.failed && check.claim.isEmpty { return "Didn't finish" }
        if check.noClaim { return "Nothing to check" }
        return check.claim.isEmpty ? check.title : check.claim
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverThumb(checkID: check.id, name: check.thumb, width: 44, height: 58, radius: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(preview)
                    .font(.geist(15, .medium))
                    .foregroundStyle(Wrap.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if unread { Circle().fill(check.look.track).frame(width: 7, height: 7) }
                    Text([handle(check.creator), Platform.name(check.platform), when].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.geist(12, unread ? .semibold : .regular)).foregroundStyle(unread ? Wrap.white : Wrap.label).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GrainGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(unread ? check.look.track.opacity(0.32) : .white.opacity(0.07), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Apple's paste button (no "allow paste" prompt), drawn as a circle that matches the search bar.
struct PasteControl: UIViewRepresentable {
    var onPaste: (String) -> Void

    func makeUIView(context: Context) -> PasteTarget {
        let target = PasteTarget()
        target.onPaste = onPaste
        target.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: ["public.url", "public.plain-text", "public.text"])
        var cfg = UIPasteControl.Configuration()
        cfg.displayMode = .iconOnly
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = UIColor(red: 36 / 255, green: 34 / 255, blue: 44 / 255, alpha: 0.9)
        cfg.baseForegroundColor = .white
        let control = UIPasteControl(configuration: cfg)
        control.target = target
        control.translatesAutoresizingMaskIntoConstraints = false
        target.addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: target.leadingAnchor),
            control.trailingAnchor.constraint(equalTo: target.trailingAnchor),
            control.topAnchor.constraint(equalTo: target.topAnchor),
            control.bottomAnchor.constraint(equalTo: target.bottomAnchor),
        ])
        return target
    }

    func updateUIView(_ view: PasteTarget, context: Context) { view.onPaste = onPaste }
}

final class PasteTarget: UIView {
    var onPaste: ((String) -> Void)?

    override func paste(itemProviders: [NSItemProvider]) {
        guard let p = itemProviders.first else { return }
        let done: (String?) -> Void = { s in
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return }
            DispatchQueue.main.async { self.onPaste?(s) }
        }
        if p.canLoadObject(ofClass: URL.self) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in done(url?.absoluteString) }
        } else if p.canLoadObject(ofClass: String.self) {
            _ = p.loadObject(ofClass: String.self) { s, _ in done(s) }
        }
    }
}


/// Account > Linked accounts > Instagram: DM a one-time code to Limbo's Instagram once, then any reel sent there gets checked
/// and lands in this list. The answer also comes back in the DM.
struct InstagramLinkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var on = true
    @State private var handle = ""
    @State private var linked = false
    @State private var username = ""
    @State private var code = ""
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MonoLabel("Instagram")
            if linked {
                Text("Linked\(username.isEmpty ? "" : " as @\(username)")").font(.geist(21, .semibold)).foregroundStyle(Ink.text)
                Text("Share any reel or post to @\(handle) in a DM. The check shows up here, and the answer comes back in the chat.")
                    .font(.geist(15.5)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                if let url = dmURL { Link(destination: url) { pill("Open the chat") } }
                Button("Unlink", role: .destructive) { Task { await unlink() } }
                    .font(.geist(14)).padding(.top, 4)
            } else if !on {
                Text("Instagram isn't set up yet.").font(.geist(21, .semibold)).foregroundStyle(Ink.text)
            } else {
                Text("Send this code to @\(handle.isEmpty ? "limbo" : handle)").font(.geist(21, .semibold)).foregroundStyle(Ink.text)
                Text(code.isEmpty ? " " : code).font(.mono(30, .medium)).foregroundStyle(Ink.text)
                    .textSelection(.enabled)
                Text("Once it's linked, share any reel to Limbo in a DM and it gets checked. The code works for 30 minutes.")
                    .font(.geist(15.5)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button { UIPasteboard.general.string = code; copied = true } label: { pill(copied ? "Copied" : "Copy code") }
                        .disabled(code.isEmpty)
                    if let url = dmURL {
                        Button { UIPasteboard.general.string = code; copied = true; UIApplication.shared.open(url) } label: { pill("Copy and open Instagram") }
                            .disabled(code.isEmpty)
                    }
                }
            }
            if let error { Text(error).font(.geist(13)).foregroundStyle(Ink.rose) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 24)
        .presentationDetents([.medium])
        .presentationBackground(Ink.card)
        .presentationDragIndicator(.visible)
        .task(id: linked) {  // runs again after Unlink, so a fresh code shows and polling restarts
            await load()
            if on && !linked && code.isEmpty { await newCode() }
            while !Task.isCancelled && !linked {  // turns to "Linked" as soon as the DM arrives
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await load()
            }
        }
    }

    private var dmURL: URL? { handle.isEmpty ? nil : URL(string: "https://ig.me/m/\(handle)") }

    private func pill(_ title: String) -> some View {
        Text(title).font(.geist(14, .semibold)).foregroundStyle(Ink.page)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Capsule().fill(Ink.text))
    }

    private func load() async {
        guard let s = try? await LimboAPI.get("/api/app/instagram") else { return }
        on = s["on"].bool
        handle = s["handle"].string
        username = s["username"].string
        withAnimation { linked = s["linked"].bool }
    }

    private func newCode() async {
        do {
            let r = try await LimboAPI.post("/api/app/instagram/code")
            code = r["code"].string
            if handle.isEmpty { handle = r["handle"].string }
        } catch let e {
            error = e.localizedDescription
        }
    }

    private func unlink() async {
        _ = try? await LimboAPI.post("/api/app/instagram/unlink")
        code = ""
        copied = false
        linked = false
    }
}

// MARK: Home, Documents and the nav between them

enum LimboPage: String, CaseIterable { case home = "Home", checks = "Checks", documents = "Documents", account = "Account" }

extension LimboPage {
    var icon: String {
        switch self {
        case .home: return "house"
        case .checks: return "checkmark.seal"
        case .documents: return "doc.text"
        case .account: return "person.crop.circle"
        }
    }
}

/// The minimal nav under the search field: four icons (Home, Checks, Documents, Account), the current one lit and filled.
struct PageNav: View {
    @Binding var page: LimboPage

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LimboPage.allCases, id: \.self) { p in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeInOut(duration: 0.2)) { page = p }
                } label: {
                    Image(systemName: page == p ? p.icon + ".fill" : p.icon)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(page == p ? Wrap.white : Wrap.label)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.rawValue)
                .accessibilityAddTraits(page == p ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Home (Beta): what your checks add up to, and what to look at next.
struct HomePage: View {
    let checks: [CheckSummary]
    var open: (String) -> Void
    var showTopic: (String) -> Void

    /// Home becomes the start page after this many finished checks.
    static let unlockAt = 10
    static func ready(_ checks: [CheckSummary]) -> Bool { answered(checks).count >= unlockAt }
    static func answered(_ checks: [CheckSummary]) -> [CheckSummary] {
        checks.filter { !$0.running && !$0.failed && !$0.noClaim && !$0.result.isEmpty }
    }

    private enum Outcome: CaseIterable { case held, mixed, didnt, unclear }
    private func outcome(_ c: CheckSummary) -> Outcome {
        let h = c.result.lowercased()
        if h.hasPrefix("not yet") || h.hasPrefix("unclear") { return .unclear }
        if h.hasPrefix("yes") || h.hasPrefix("mostly") || h.hasPrefix("true") { return .held }
        if h.hasPrefix("no") || h.hasPrefix("not quite") || h.hasPrefix("false") { return .didnt }
        if h.hasPrefix("partly") || h.hasPrefix("half") { return .mixed }
        // older headlines: go by the parts
        let p = Set(c.parts)
        if p.contains("contradicted") { return p.contains("documented") ? .mixed : .didnt }
        if p.contains("documented") { return .held }
        return .unclear
    }
    private func info(_ o: Outcome) -> (String, Color) {
        switch o {
        case .held: return ("Held up", Wrap.result("documented").1)
        case .mixed: return ("Partly", Wrap.result("reported_only").1)
        case .didnt: return ("Didn\u{2019}t hold up", Wrap.result("contradicted").1)
        case .unclear: return ("Not clear yet", Wrap.result("unsettled").1)
        }
    }

    private func top(_ keys: [String], _ n: Int) -> [(String, Int)] {
        Dictionary(keys.filter { !$0.isEmpty }.map { ($0, 1) }, uniquingKeysWith: +)
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(n).map { ($0.key, $0.value) }
    }

    var body: some View {
        let done = HomePage.answered(checks)
        let counts = Dictionary(grouping: done, by: { outcome($0) }).mapValues(\.count)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("Home").font(.archivo(30, wide: true)).foregroundStyle(Wrap.white).accessibilityAddTraits(.isHeader)
                    Text("BETA").font(.mono(10.5, .medium)).tracking(1.1).foregroundStyle(Wrap.label)
                        .padding(.horizontal, 7).padding(.vertical, 3).overlay(Capsule().stroke(Wrap.label.opacity(0.6), lineWidth: 1))
                    Spacer()
                }
                .padding(.horizontal, 4)
                if done.count < HomePage.unlockAt {
                    Text("Home fills in as you check. \(done.count) of \(HomePage.unlockAt) videos so far.")
                        .font(.geist(13)).foregroundStyle(Wrap.label).padding(.horizontal, 4)
                }
                if !done.isEmpty { scoreCard(done.count, counts) }
                let tricks = top(done.map(\.trick), 4)
                if !tricks.isEmpty { listCard("Tricks you\u{2019}ve caught", tricks, tap: nil) }
                let topics = top(done.map(\.topic).filter { $0 != "Other" }, 5)
                if !topics.isEmpty { listCard("What you check", topics, tap: showTopic) }
                let creators = top(done.map { handle($0.creator) }, 3)
                if !creators.isEmpty { listCard("Who you check most", creators, tap: nil) }
                suggested(done)
                Color.clear.frame(height: 20)
            }
            .padding(.horizontal, 14).padding(.top, 6)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func scoreCard(_ total: Int, _ counts: [Outcome: Int]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel("Videos you\u{2019}ve checked")
            Text("\(total)").font(.archivo(44)).foregroundStyle(Wrap.white)
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(Outcome.allCases, id: \.self) { o in
                        let n = counts[o] ?? 0
                        if n > 0 { Rectangle().fill(info(o).1).frame(width: max(4, g.size.width * CGFloat(n) / CGFloat(max(total, 1)) - 2)) }
                    }
                }
            }
            .frame(height: 8).clipShape(Capsule())
            ForEach(Outcome.allCases, id: \.self) { o in
                HStack {
                    Circle().fill(info(o).1).frame(width: 8, height: 8)
                    Text(info(o).0).font(.geist(14)).foregroundStyle(Wrap.white)
                    Spacer()
                    Text("\(counts[o] ?? 0)").font(.mono(13, .medium)).foregroundStyle(Wrap.meta)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(18)
    }

    private func listCard(_ label: String, _ rows: [(String, Int)], tap: ((String) -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WrapLabel(label)
            ForEach(rows.indices, id: \.self) { i in
                let r = rows[i]
                Button { tap?(r.0) } label: {
                    HStack {
                        Text(r.0).font(.geist(15)).foregroundStyle(Wrap.white).lineLimit(1)
                        Spacer()
                        Text("\(r.1)").font(.mono(13, .medium)).foregroundStyle(Wrap.meta)
                        if tap != nil { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Wrap.label) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(tap == nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(18)
    }

    /// Questions your recent checks left open: each opens its check, where you can look into it.
    @ViewBuilder private func suggested(_ done: [CheckSummary]) -> some View {
        let picks = done.prefix(12).compactMap { c in c.keepAsking.first.map { (c, $0) } }.prefix(3)
        if !picks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                WrapLabel("Worth asking next")
                ForEach(Array(picks).indices, id: \.self) { i in
                    let pair = Array(picks)[i]
                    Button { open(pair.0.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pair.1).font(.geist(15)).foregroundStyle(Wrap.white).multilineTextAlignment(.leading)
                            Text(pair.0.title.isEmpty ? pair.0.claim : pair.0.title).font(.geist(12)).foregroundStyle(Wrap.label).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .wrapCard(18)
        }
    }
}

/// Every document your checks used, most used first. Tap one to read what the checks quoted from it.
struct DocumentsPage: View {
    let query: String
    var open: (String) -> Void
    var read: (ReaderDeck) -> Void
    @State private var docs: [DocumentItem] = []
    @State private var loaded = false
    @State private var error: String?

    private var shown: [DocumentItem] {
        guard !query.isEmpty else { return docs }
        return docs.map { d in (d, Search.score([(d.name, 3), (d.title, 2), (d.what, 2), (d.kindName, 1),
                                                 (d.checks.map(\.title).joined(separator: " "), 1)], query)) }
            .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    var body: some View {
        let list = shown
        List {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Documents").font(.archivo(30, wide: true)).foregroundStyle(Wrap.white).accessibilityAddTraits(.isHeader)
                Spacer()
                if loaded { Text("\(docs.count)").font(.mono(13, .medium)).foregroundStyle(Wrap.label) }
            }
            .padding(.horizontal, 4).padding(.top, 2).plainRow()
            if let error, docs.isEmpty {
                StateCard(label: "Couldn't load", title: "Documents didn't load.", text: error, button: "Try again") { Task { await load() } }
                    .plainRow()
            } else if loaded && list.isEmpty {
                Text(query.isEmpty ? "Documents your checks use show up here." : "Nothing matches \u{201C}\(query)\u{201D}")
                    .font(.geist(15)).foregroundStyle(Wrap.meta).padding(.top, 16).plainRow()
            } else if !query.isEmpty {
                WrapLabel(list.count == 1 ? "1 match" : "\(list.count) matches").padding(.horizontal, 6).padding(.top, 8).plainRow()
            }
            ForEach(list) { d in
                Button { if !d.passages.isEmpty { read(ReaderDeck(items: d.passages)) } else if let c = d.checks.first { open(c.id) } } label: { row(d) }
                    .buttonStyle(.plain)
                    .plainRow()
                    .contextMenu {
                        ForEach(d.checks, id: \.id) { c in
                            Button(c.title.isEmpty ? "Open the check" : c.title, systemImage: "doc.text.magnifyingglass") { open(c.id) }
                        }
                        if let u = URL(string: d.url), !d.url.isEmpty { Link(destination: u) { Label("Open the page", systemImage: "arrow.up.right") } }
                    }
            }
            Color.clear.frame(height: 20).plainRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .task { if !loaded { await load() } }
    }

    private func row(_ d: DocumentItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(d.name).font(.geist(16, .semibold)).foregroundStyle(Wrap.white).lineLimit(2)
            let line = d.what.isEmpty ? d.title : d.what
            if !line.isEmpty { Text(line).font(.geist(14)).foregroundStyle(Wrap.body).lineLimit(2) }
            Text([d.kindName, d.checks.count == 1 ? "1 check" : "\(d.checks.count) checks"].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ").uppercased())
                .font(.mono(10.5, .medium)).tracking(1).foregroundStyle(Wrap.label).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(16)
    }

    private func load() async {
        do {
            let out = try await LimboAPI.get("/api/documents")
            docs = out["documents"].array.map(DocumentItem.init)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}
