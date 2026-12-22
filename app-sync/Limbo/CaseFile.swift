import SwiftUI

// The Evidence side as a case file: a folder per part of the claim, each opening onto its papers,
// and every paper opening in a reader with the exact words highlighted in the page they came from.

/// Papers to read, swiped like pages, starting at one of them.
struct ReaderDeck: Identifiable {
    let id = UUID()
    let items: [SourceItem]
    var start = 0
    /// Part id -> "Part 1", for the chip that says which part a paper backs.
    var partNames: [String: String] = [:]
}

/// One part's folder: its question, how it came out, and what's inside.
struct PartFolder: Identifiable {
    let number: Int
    let part: PartResult
    let papers: [SourceItem]
    let docs: [SettleDoc]
    var id: String { part.id }
}

func partFolders(_ c: CheckDetail) -> [PartFolder] {
    c.parts.enumerated().map { pair in
        let p = pair.element
        return PartFolder(number: pair.offset + 1, part: p,
                   papers: c.sources.filter { $0.partIDs.contains(p.id) },
                   docs: c.settle.filter { $0.partIDs.contains(p.id) || ($0.partIDs.isEmpty && c.parts.count == 1) })
    }
}

func partNames(_ c: CheckDetail) -> [String: String] {
    Dictionary(c.parts.enumerated().map { pair in (pair.element.id, "Part \(pair.offset + 1)") }, uniquingKeysWith: { a, _ in a })
}

// MARK: The drawer

struct CaseFile: View {
    let check: CheckDetail
    let found: [SourceItem]
    var openStarted: () -> Void
    var openPart: (PartFolder) -> Void
    var read: (ReaderDeck) -> Void
    var glow: Color = .white

    var body: some View {
        let folders = partFolders(check)
        let filed = Set(folders.flatMap { $0.papers.map(\.id) })
        let chain = check.sources.filter { $0.ref.hasPrefix("S") }
        let loose = check.sources.filter { !filed.contains($0.id) && !$0.ref.hasPrefix("S") }
        VStack(alignment: .leading, spacing: 12) {
            let line = check.started.isEmpty ? check.who : check.started
            if !line.isEmpty || !chain.isEmpty {
                Button(action: openStarted) {
                    FolderCard(tab: "Where it started", count: chain.count) {
                        Text(line.isEmpty ? "The trail back from the post" : line)
                            .font(.archivo(18)).foregroundStyle(Wrap.white)
                            .lineLimit(check.started.isEmpty ? 3 : nil)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .buttonStyle(FolderPress())
                .accessibilityHint("Shows where it started, with a link to the source")
            }
            ForEach(folders) { f in
                Button { openPart(f) } label: {
                    FolderCard(tab: "Part \(f.number)", dot: Wrap.result(f.part.result).1, thin: f.papers.isEmpty && f.docs.isEmpty) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(f.part.question).font(.geist(16, .semibold)).foregroundStyle(Wrap.white)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Chip(text: Wrap.result(f.part.result).0, color: Wrap.result(f.part.result).1)
                            }
                            if f.papers.isEmpty && f.docs.isEmpty {
                                Text("Nothing filed for this part").font(.geist(13)).foregroundStyle(Wrap.label)
                            } else {
                                Text(f.papers.isEmpty ? "No documents found" : (f.papers.count == 1 ? "1 document" : "\(f.papers.count) documents"))
                                    .font(.geist(13)).foregroundStyle(Wrap.label).padding(.top, 2)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(f.part.question). \(Wrap.result(f.part.result).0). \(summary(f))")
                    }
                }
                .buttonStyle(FolderPress())
            }
            if !found.isEmpty {
                Button { read(ReaderDeck(items: found, partNames: partNames(check))) } label: {
                    FolderCard(tab: "Found for your questions", count: found.count) {
                        Text(found.count == 1 ? "1 source a follow-up turned up" : "\(found.count) sources your follow-ups turned up")
                            .font(.geist(15)).foregroundStyle(Wrap.body)
                    }
                }
                .buttonStyle(FolderPress())
            }
            if !loose.isEmpty {
                Button { read(ReaderDeck(items: loose, partNames: partNames(check))) } label: {
                    FolderCard(tab: "Other papers", count: loose.count) {
                        Text(loose.map(\.name).uniqued().prefix(3).joined(separator: ", "))
                            .font(.geist(15)).foregroundStyle(Wrap.body).lineLimit(2)
                    }
                }
                .buttonStyle(FolderPress())
            }
        }
    }

    private func summary(_ f: PartFolder) -> String {
        if f.papers.isEmpty && f.docs.isEmpty { return "Nothing filed for this part" }
        var bits: [String] = []
        if !f.papers.isEmpty { bits.append(f.papers.count == 1 ? "1 paper" : "\(f.papers.count) papers") }
        let foundDocs = f.docs.filter { $0.status == "found" }.count
        let missing = f.docs.filter { $0.status != "found" }.count
        if foundDocs > 0 { bits.append(foundDocs == 1 ? "settling record found" : "\(foundDocs) settling records found") }
        if missing > 0 { bits.append(missing == 1 ? "1 record out of reach or missing" : "\(missing) records out of reach or missing") }
        return bits.joined(separator: " · ")
    }
}

extension Array where Element == String {
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}

/// The folder's face, drawn instead of said: one small page per paper. The settling record, when it
/// was found, is lit in the check's color; records that would settle it but were out of reach are dashed.
struct PaperIcons: View {
    let folder: PartFolder
    let glow: Color
    private let most = 9

    private enum Mode { case lit, plain, missing }

    private var pages: [Mode] {
        let found = Set(folder.docs.filter { $0.status == "found" }.map(\.id))
        let litPapers = folder.papers.filter { found.contains($0.docID) }.count
        // A found record with no paper of its own still gets its page.
        let litDocs = folder.docs.filter { d in d.status == "found" && !folder.papers.contains(where: { p in p.docID == d.id }) }.count
        let lit = litPapers + litDocs
        let plain = folder.papers.count - litPapers
        let missing = folder.docs.filter { $0.status != "found" }.count
        return Array(repeating: .lit, count: lit) + Array(repeating: .plain, count: plain) + Array(repeating: .missing, count: missing)
    }

    var body: some View {
        let all = pages
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(all.prefix(most).enumerated()), id: \.offset) { pair in glyph(pair.element) }
            if all.count > most {
                Text("+\(all.count - most)").font(.mono(10.5)).foregroundStyle(Wrap.label).padding(.leading, 2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func glyph(_ m: Mode) -> some View {
        let page = MiniPage()
        ZStack {
            switch m {
            case .lit:
                page.fill(glow)
                    .shadow(color: glow.opacity(0.9), radius: 6)
                    .shadow(color: glow.opacity(0.5), radius: 14)
                MiniFold().fill(.black.opacity(0.25))
                lines(.black.opacity(0.35))
            case .plain:
                page.fill(.white.opacity(0.07))
                page.stroke(.white.opacity(0.32), lineWidth: 1)
                MiniFold().stroke(.white.opacity(0.32), lineWidth: 1)
                lines(.white.opacity(0.22))
            case .missing:
                page.stroke(.white.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2]))
                MiniFold().stroke(.white.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2]))
            }
        }
        .frame(width: m == .lit ? 17 : 14, height: m == .lit ? 22 : 18)
    }

    private func lines(_ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            ForEach(0..<3, id: \.self) { i in Capsule().fill(c).frame(width: i == 2 ? 5 : 8, height: 1.2) }
        }
        .offset(x: -0.5, y: 2)
    }
}

/// A page with its top right corner folded down.
struct MiniPage: Shape {
    func path(in r: CGRect) -> Path {
        let f = r.width * 0.32, c: CGFloat = 1.5
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// The folded corner of a MiniPage.
struct MiniFold: Shape {
    func path(in r: CGRect) -> Path {
        let f = r.width * 0.32
        var p = Path()
        p.move(to: CGPoint(x: r.maxX - f, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
        p.closeSubpath()
        return p
    }
}

/// A folder with a tab: the tab says what's inside, the face shows the gist.
struct FolderCard<Content: View>: View {
    let tab: String
    var dot: Color? = nil
    var count = 0
    var thin = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
                Text(tab.uppercased()).font(.mono(10.5, .medium)).tracking(1.1).foregroundStyle(Wrap.meta)
                if count > 0 { Text("\(count)").font(.mono(10.5)).foregroundStyle(Wrap.label) }
            }
            .padding(.leading, 14)
            .frame(height: 24)
            content()
                .padding(.horizontal, 16)
                .padding(.top, thin ? 14 : 20)
                .padding(.bottom, thin ? 16 : 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(thin ? 0.6 : 1)
        }
        .background(FolderShape(tabWidth: tabWidth).fill(Color(hex: 0x17151C).opacity(0.92)))
        .overlay(FolderShape(tabWidth: tabWidth).stroke(.white.opacity(0.10), lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Wrap.label)
                .padding(14)
        }
        .contentShape(FolderShape(tabWidth: tabWidth))
    }

    private var tabWidth: CGFloat { CGFloat(tab.count) * 7.4 + (dot == nil ? 0 : 13) + (count > 0 ? 18 : 0) + 34 }
}

/// A file folder: a tab on the top left, then the body.
struct FolderShape: Shape {
    var tabWidth: CGFloat
    var tabHeight: CGFloat = 24
    var radius: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, r = radius, t = tabHeight
        let tw = min(max(tabWidth, 60), w - 2 * r)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h - r))
        p.addLine(to: CGPoint(x: 0, y: 10))
        p.addQuadCurve(to: CGPoint(x: 10, y: 0), control: .zero)
        p.addLine(to: CGPoint(x: tw - 12, y: 0))
        p.addCurve(to: CGPoint(x: tw + 8, y: t), control1: CGPoint(x: tw - 2, y: 0), control2: CGPoint(x: tw - 2, y: t))
        p.addLine(to: CGPoint(x: w - r, y: t))
        p.addQuadCurve(to: CGPoint(x: w, y: t + r), control: CGPoint(x: w, y: t))
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        p.closeSubpath()
        return p
    }
}

/// Folders give a little as you press them, like card stock.
struct FolderPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: One part's file

/// A part, opened from its folder. It comes up half way: the question, the answer, and the words from the
/// record that settles it. Other papers sit below, one short line each.
struct PartFileSheet: View {
    let folder: PartFolder
    let check: CheckDetail
    let highlight: Color
    @State private var deck: ReaderDeck?
    @State private var detent: PresentationDetent = .medium

    /// The paper that is the settling record's own words, else the first record among the papers.
    private var key: SourceItem? {
        let found = folder.docs.filter { $0.status == "found" }.map(\.id)
        return folder.papers.first { found.contains($0.docID) } ?? folder.papers.first { $0.kind == "document" }
    }
    private var others: [SourceItem] { folder.papers.filter { $0.id != key?.id } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        MonoLabel("Part \(folder.number)")
                        Spacer()
                        Chip(text: Wrap.result(folder.part.result).0, color: Wrap.result(folder.part.result).1)
                    }
                    Text(folder.part.question).font(.geist(21, .semibold)).foregroundStyle(Ink.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if !folder.part.line.isEmpty {
                        Text(folder.part.line).font(.geist(15.5)).foregroundStyle(Ink.soft).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let key {
                    Button { open(key) } label: { recordCard(key) }.buttonStyle(.plain)
                } else if let d = folder.docs.first {
                    missing(d)
                }
                if !others.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        MonoLabel(key == nil ? "Relevant documents" : "Other relevant documents").padding(.bottom, 4)
                        ForEach(others) { s in
                            Button { open(s) } label: { OtherRow(source: s) }.buttonStyle(.plain)
                        }
                    }
                } else if key == nil && folder.docs.isEmpty {
                    Text("Nothing was filed for this part.").font(.geist(15)).foregroundStyle(Ink.soft)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 30)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackground(Ink.card)
        .presentationDragIndicator(.visible)
        .sheet(item: $deck) { d in ReaderSheet(deck: d, highlight: highlight) }
    }

    private func open(_ s: SourceItem) {
        let all = (key.map { [$0] } ?? []) + others
        deck = ReaderDeck(items: all, start: all.firstIndex(of: s) ?? 0, partNames: partNames(check))
    }

    /// The settling record's own words, on paper. Tap to read them in place.
    private func recordCard(_ s: SourceItem) -> some View {
        let doc = folder.docs.first { $0.id == s.docID }
        return VStack(alignment: .leading, spacing: 8) {
            Text((doc?.name ?? s.name).uppercased()).font(.mono(10, .medium)).tracking(0.8).foregroundStyle(Ink.paperInk.opacity(0.6))
            Text("\u{201C}\(Tidy.text(s.passage))\u{201D}").font(.geist(16)).foregroundStyle(Ink.paperInk).lineSpacing(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Text("Read it in the record").font(.geist(13.5, .semibold))
                Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Ink.paperInk)
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.white, Ink.paper], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 10))
    }

    /// A record we couldn't get, said plainly in grey.
    private func missing(_ d: SettleDoc) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(d.name).font(.geist(15, .semibold)).foregroundStyle(Ink.dim)
            Text([Wrap.docStatus(d.status).0 + ".", d.holder.isEmpty ? "" : "Held by \(d.holder)."].filter { !$0.isEmpty }.joined(separator: " "))
                .font(.geist(14)).foregroundStyle(Ink.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.muted.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}

/// Another paper for a part, in one short line: who, and what it is.
struct OtherRow: View {
    let source: SourceItem

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Wrap.source(source.kind)).frame(width: 7, height: 7)
            (Text(source.name).font(.geist(14.5, .semibold)).foregroundColor(Ink.text)
             + Text(gist.isEmpty ? "" : "  \(gist)").font(.geist(14)).foregroundColor(Ink.muted))
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted)
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
        .contentShape(Rectangle())
    }

    /// The checker's few words on what it is; older checks fall back to the kind of source.
    private var gist: String { source.what.isEmpty ? source.kindName : source.what }
}

// MARK: The reader

/// Saved pages, fetched once per run of the app.
@MainActor
final class PageCache {
    static let shared = PageCache()
    private var pages: [String: String] = [:]

    func text(_ sourceID: String) async -> String? {
        if let t = pages[sourceID] { return t }
        guard let j = try? await LimboAPI.get("/api/check/sources/\(sourceID)") else { return nil }
        let t = j["text"].string
        pages[sourceID] = t
        return t
    }
}

struct ReaderSheet: View {
    let deck: ReaderDeck
    let highlight: Color
    @State private var page = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(deck.items.count > 1 ? "\(page + 1) of \(deck.items.count)" : "Source")
                    .font(.mono(12, .medium)).foregroundStyle(Ink.paperInk.opacity(0.6))
                Spacer()
                Button { dismiss() } label: {
                    Text("Done").font(.geist(14, .semibold)).foregroundStyle(Ink.paper)
                        .padding(.horizontal, 16).frame(height: 34)
                        .background(Ink.paperInk, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 6)
            TabView(selection: $page) {
                ForEach(Array(deck.items.enumerated()), id: \.element.id) { pair in
                    ReaderPage(source: pair.element, partNames: deck.partNames, highlight: highlight).tag(pair.offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(Ink.paper)
        .onChange(of: page) { _, _ in UISelectionFeedbackGenerator().selectionChanged() }
        .closesKeyboard(when: page)
        .onDisappear { closeKeyboard() }
        .onAppear { page = min(deck.start, max(deck.items.count - 1, 0)) }
        .presentationDetents([.large])
        .presentationBackground(Ink.paper)
        .presentationDragIndicator(.visible)
    }
}

/// One saved page, scrolled to the words we used, with them highlighted. The name stays pinned at the top,
/// and the magnifying glass searches the whole page.
struct ReaderPage: View {
    let source: SourceItem
    let partNames: [String: String]
    let highlight: Color
    @State private var text: String?
    @State private var loaded = false
    @State private var above = 1800
    @State private var below = 2600
    /// Off: only the paragraphs around the words, without menus and page furniture. On: the page as saved.
    @State private var wide = false
    @State private var finding = false
    @State private var find = ""
    @State private var hits: [Range<String.Index>] = []
    @State private var hitIndex = 0
    @FocusState private var findFocused: Bool
    private let findColor = Color(hex: 0xFFD35C)

    var body: some View {
        VStack(spacing: 0) {
            pinned
            Rectangle().fill(Ink.paperInk.opacity(0.12)).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        details
                        bodyText
                        link
                        Color.clear.frame(height: 30)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 14)
                }
                .scrollDismissesKeyboard(.interactively)
                .task(id: source.id) {
                    if !source.sourceID.isEmpty { text = await PageCache.shared.text(source.sourceID) }
                    loaded = true
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo("hit", anchor: .center) }
                }
                .onChange(of: hitIndex) { _, _ in withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("hit", anchor: .center) } }
                .onChange(of: hits) { _, _ in withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("hit", anchor: .center) } }
            }
        }
        .background(Ink.paper)
        .onChange(of: find) { _, q in search(q) }
    }

    /// Always in view: who made it, the page's title, and the search.
    private var pinned: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name).font(.geist(19, .semibold)).foregroundStyle(Ink.paperInk)
                        .fixedSize(horizontal: false, vertical: true)
                    if !source.title.isEmpty && source.title != source.name {
                        Text(Tidy.text(source.title)).font(.geist(13.5)).foregroundStyle(Ink.paperInk.opacity(0.6))
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if text?.isEmpty == false {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { finding.toggle() }
                        findFocused = finding
                        if !finding { find = "" }
                    } label: {
                        Image(systemName: finding ? "xmark" : "magnifyingglass")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.paperInk)
                            .frame(width: 34, height: 34)
                            .background(Ink.paperInk.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(finding ? "Close search" : "Search this page")
                }
            }
            if finding {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.paperInk.opacity(0.5))
                    TextField("", text: $find, prompt: Text("Search this page").foregroundColor(Ink.paperInk.opacity(0.4)))
                        .font(.geist(15)).foregroundStyle(Ink.paperInk)
                        .focused($findFocused)
                        .submitLabel(.search)
                        .onSubmit { step(1) }
                    if !find.isEmpty {
                        Text(hits.isEmpty ? "None" : "\(hitIndex + 1) of \(hits.count)")
                            .font(.mono(11)).foregroundStyle(Ink.paperInk.opacity(0.55)).fixedSize()
                        Button { step(-1) } label: { Image(systemName: "chevron.up") }.disabled(hits.count < 2)
                        Button { step(1) } label: { Image(systemName: "chevron.down") }.disabled(hits.count < 2)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink.paperInk)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Ink.paperInk.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
                .pullDownClosesKeyboardInSheet($findFocused)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    tags
                    Spacer(minLength: 8)
                    date
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) { tags }
                    date
                }
            }
            if !source.tells.isEmpty {
                Text(source.tells).font(.geist(14.5)).foregroundStyle(Ink.paperInk).lineSpacing(2)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.paperInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    /// Which parts this paper backs, said once: "Backs part 1", "Backs parts 1, 2, 3".
    private var backs: String {
        let nums = source.partIDs.compactMap { partNames[$0] }.map { $0.replacingOccurrences(of: "Part ", with: "") }
        if nums.isEmpty { return "" }
        return nums.count == 1 ? "Backs part \(nums[0])" : "Backs parts \(nums.joined(separator: ", "))"
    }

    @ViewBuilder private var tags: some View {
        if !source.kindName.isEmpty {
            Text(source.kindName.uppercased()).font(.mono(10)).tracking(0.6).foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Ink.label(source.kind), in: RoundedRectangle(cornerRadius: 3))
        }
        if !backs.isEmpty {
            Text(backs.uppercased()).font(.mono(10)).tracking(0.6).foregroundStyle(Ink.paperInk)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(highlight.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
        }
    }

    @ViewBuilder private var date: some View {
        if !source.date.isEmpty {
            Text(source.date).font(.mono(11)).foregroundStyle(Ink.paperInk.opacity(0.55)).lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder private var bodyText: some View {
        let searching = finding && !hits.isEmpty
        let range: Range<String.Index>? = text.flatMap { t -> Range<String.Index>? in searching ? Optional(hits[min(hitIndex, hits.count - 1)]) : Cut.find(t, source) }
        if let text, !text.isEmpty {
            let cut = Cut(text: text, range: range, above: searching ? 1500 : above, below: searching ? 1500 : below, trim: !wide && !searching)
            if cut.moreAbove && !searching {
                more("Show more above") { if wide { above += 4000 } else { wide = true } }
            }
            ForEach(Array(cut.before.enumerated()), id: \.offset) { pair in paragraph(Text(pair.element)) }
            if cut.hasHit { paragraph(cut.hit(searching ? findColor : highlight)).id("hit") }
            ForEach(Array(cut.after.enumerated()), id: \.offset) { pair in paragraph(Text(pair.element)) }
            if cut.moreBelow && !searching {
                more("Show more below") { if wide { below += 4000 } else { wide = true } }
            }
        } else if loaded || source.sourceID.isEmpty {
            // No saved page (older checks): the words we kept are still the receipt.
            if !source.passage.isEmpty {
                paragraph(Text(AttributedString(Tidy.text(source.passage), highlight: highlight)))
            }
            Text("The full page wasn't saved with this check.").font(.geist(13)).foregroundStyle(Ink.paperInk.opacity(0.55))
        } else {
            ProgressView().tint(Ink.paperInk).frame(maxWidth: .infinity).padding(.top, 40)
        }
    }

    @ViewBuilder private var link: some View {
        if let url = URL(string: source.url), !source.url.isEmpty {
            Link(destination: url) {
                HStack {
                    Text("Open the page").font(.geist(15, .semibold))
                    Spacer()
                    Image(systemName: "arrow.up.right")
                }
                .foregroundStyle(Ink.paper)
                .padding(.horizontal, 18)
                .frame(height: 48)
                .background(Ink.paperInk, in: Capsule())
            }
            .padding(.top, 8)
            Text(url.host ?? source.url).font(.mono(11)).foregroundStyle(Ink.paperInk.opacity(0.5))
        }
    }

    private func search(_ q: String) {
        guard let text, q.trimmingCharacters(in: .whitespaces).count >= 2 else { hits = []; hitIndex = 0; return }
        var found: [Range<String.Index>] = []
        var from = text.startIndex
        while found.count < 200, let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            found.append(r)
            from = r.upperBound
        }
        hitIndex = 0
        hits = found
    }

    private func step(_ by: Int) {
        guard !hits.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        hitIndex = (hitIndex + by + hits.count) % hits.count
    }

    private func paragraph(_ t: Text) -> some View {
        t.font(.geist(16)).foregroundStyle(Ink.paperInk).lineSpacing(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func more(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.geist(13.5, .semibold)).foregroundStyle(Ink.paperInk.opacity(0.7))
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(Ink.paperInk.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

extension AttributedString {
    init(_ s: String, highlight: Color) {
        self.init(s)
        self.backgroundColor = highlight.opacity(0.38)
    }
}

/// Saved pages carry web leftovers: **bold marks**, [links](https://…), bare addresses, [1] footnote marks.
/// The reader shows the words without them. The highlight is found first, on the page as saved.
enum Tidy {
    private static let rules: [(String, String)] = [
        ("!\\[[^\\]]*\\]\\([^)]*\\)", ""),                     // images
        ("\\[([^\\]]+)\\]\\((?:https?:|/|#)[^)]*\\)", "$1"),    // [words](link) -> words
        ("\\(\\s*(?:https?://|www\\.)[^)\\s]*\\s*\\)", ""),     // (https://…)
        ("<?(?:https?://|www\\.)[^\\s>)]+>?", ""),              // bare addresses
        ("\\[\\s*\\d+(?:\\s*[,–-]\\s*\\d+)*\\s*\\]", ""),       // [1], [2, 3]
        ("\\*{1,3}|_{2,}|`+", ""),                              // **bold**, __x__, `code`
        ("(?m)^\\s{0,3}#{1,6}\\s+", ""),                        // # headings
        ("(?m)^\\s*[-*+]\\s+", "• "),                           // list marks
        ("\\S*://\\S*", ""),                                   // pieces of addresses, like "://"
        ("\\(\\s*\\)|\\[\\s*\\]|\\{\\s*\\}", ""),                   // empty brackets left behind
        ("[ \\t\\r]+", " "),
        (" +([,.;:])", "$1"),
    ]

    static func text(_ s: String) -> String {
        var out = s
        for (pattern, with) in rules {
            out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return out
    }
}

/// A window of a saved page around one range: the paragraphs before, the one holding it, the ones after.
struct Cut {
    let before: [String]
    let hitLead: String
    let hitWords: String
    let hitTail: String
    let after: [String]
    let moreAbove: Bool
    let moreBelow: Bool
    var hasHit: Bool { !hitWords.isEmpty }

    /// With trim on, the window starts at the reading: page furniture (menus, bylines, credits, link lists)
    /// is left out, a couple of paragraphs lead in, and it stops where the article seems to end.
    init(text: String, range: Range<String.Index>?, above: Int, below: Int, trim: Bool = false) {
        guard let r = range else {
            // We can't find the words: show the top of the page, from where the writing starts.
            let head = String(text.prefix(below + above))
            var lines = Cut.paragraphs(head)
            var dropped = 0
            if trim, let first = lines.firstIndex(where: Cut.isProse) {
                dropped = first
                lines = Array(lines[first...])
                (lines, _) = Cut.untilFurniture(lines)
            }
            before = []
            hitLead = ""
            hitWords = ""
            hitTail = ""
            after = lines
            moreAbove = dropped > 0
            moreBelow = text.count > head.count || trim
            return
        }
        let start = text.index(r.lowerBound, offsetBy: -above, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: below, limitedBy: text.endIndex) ?? text.endIndex
        let preParts = String(text[start..<r.lowerBound]).components(separatedBy: "\n")
        let postParts = String(text[r.upperBound..<end]).components(separatedBy: "\n")
        // The range's own paragraph runs from the last line break before it to the next one after.
        hitLead = Tidy.text(preParts.last ?? "")
        hitTail = Tidy.text(postParts.first ?? "")
        hitWords = Tidy.text(String(text[r]))
        let pre = Cut.clean(Array(preParts.dropLast()))
        let post = Cut.clean(Array(postParts.dropFirst()))
        if trim {
            // Lead in with the nearest two paragraphs of real writing, nothing else.
            let lead = Array(pre.filter(Cut.isProse).suffix(2))
            let (tail, cutShort) = Cut.untilFurniture(post)
            before = lead
            after = tail
            moreAbove = lead.count < pre.count || start > text.startIndex
            moreBelow = cutShort || end < text.endIndex
        } else {
            before = pre
            after = post
            moreAbove = start > text.startIndex
            moreBelow = end < text.endIndex
        }
    }

    /// Real writing: a sentence or more, not a menu item, a byline or a list of names.
    static func isProse(_ line: String) -> Bool {
        if line.contains("|") || line.contains(" · ") { return false }
        let words = line.split(whereSeparator: { $0 == " " }).count
        let letters = line.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letters * 10 >= line.count * 6 else { return false }
        // A list of names ("Ana Ruiz, Ben Lo, Chen Wu") has a comma every couple of words.
        if words >= 4 && line.filter({ $0 == "," }).count * 3 >= words { return false }
        let ends = line.last.map { ".?!\u{201D}\")".contains($0) } ?? false
        return words >= 12 || (words >= 5 && ends)
    }

    /// Leftovers no one reads: symbols, a lone word like "FAQ" or "Share".
    static func isJunk(_ line: String) -> Bool {
        let letters = line.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if letters < 3 { return true }
        let words = line.split(whereSeparator: { $0 == " " }).count
        let ends = line.last.map { ".?!:\u{201D}\")".contains($0) } ?? false
        return words <= 2 && !ends && line.count < 24
    }

    /// The paragraphs after the reading, up to where three non-sentences in a row say the article is over
    /// (footers, related links, share buttons).
    static func untilFurniture(_ ps: [String]) -> ([String], Bool) {
        var out: [String] = []
        var run = 0
        for (i, p) in ps.enumerated() {
            if isProse(p) { run = 0 } else { run += 1 }
            if run >= 3 { return (Array(out.dropLast(2)), i < ps.count) }
            out.append(p)
        }
        return (out, false)
    }

    func hit(_ color: Color) -> Text {
        Text(hitLead.trimmingLeading) + Text(AttributedString(hitWords, highlight: color)) + Text(hitTail)
    }

    static func find(_ text: String, _ s: SourceItem) -> Range<String.Index>? {
        let words = s.passage.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{201C}\u{201D}\""))
            .replacingOccurrences(of: " \u{2026}", with: "")
        if !words.isEmpty, let r = text.range(of: words) { return r }
        if !words.isEmpty, let r = text.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) { return r }
        // The server's offset counts unicode scalars, like Python.
        guard s.location >= 0, s.location < text.unicodeScalars.count else { return nil }
        let a = text.unicodeScalars.index(text.unicodeScalars.startIndex, offsetBy: s.location)
        let lo = text.rangeOfComposedCharacterSequence(at: a).lowerBound
        let hi = text.index(lo, offsetBy: max(words.count, 40), limitedBy: text.endIndex) ?? text.endIndex
        return lo..<hi
    }

    static func paragraphs(_ s: String) -> [String] { clean(s.components(separatedBy: "\n")) }

    static func clean(_ ps: [String]) -> [String] {
        ps.map { Tidy.text($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !isJunk($0) }
    }
}

extension String {
    var trimmingLeading: String { String(drop { $0 == " " }) }
}

// MARK: Search results

struct SearchHit: Identifiable, Equatable {
    let id: String
    let source: SourceItem
    let sentence: String
}

struct SearchResults: Equatable {
    let query: String
    let hits: [SearchHit]
    let partial: Bool
    let pages: Int

    init(_ j: JSON, check: CheckDetail) {
        query = j["query"].string
        partial = j["partial"].bool
        pages = j["pages"].int
        hits = j["results"].array.map { r in
            let known = check.sources.first { $0.sourceID == r["source_id"].string && !$0.sourceID.isEmpty }
            var s = SourceItem(id: "\(r["source_id"].string)-\(r["location"].int)", ref: r["ref"].string, name: r["name"].string,
                               title: r["title"].string, url: r["url"].string, date: known?.date ?? "", kind: r["label"].string,
                               passage: r["sentence"].string, tells: "", maker: known?.maker ?? "", makerInterest: "")
            s.sourceID = r["source_id"].string
            s.location = r["location"].int
            s.partIDs = known?.partIDs ?? []
            return SearchHit(id: s.id, source: s, sentence: r["sentence"].string)
        }
    }
}

struct SearchResultsView: View {
    let results: SearchResults?
    let busy: Bool
    let query: String
    var open: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let results, !results.hits.isEmpty {
                WrapLabel(label(results)).padding(.horizontal, 2)
                ForEach(Array(results.hits.enumerated()), id: \.element.id) { pair in
                    Button { open(pair.offset) } label: { row(pair.element) }.buttonStyle(.plain)
                }
            } else if busy {
                HStack(spacing: 8) { PulseDot(); Text("Searching the pages").font(.geist(14)).foregroundStyle(Wrap.meta) }
                    .padding(.top, 8)
            } else if results != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No page this check read mentions \u{201C}\(query)\u{201D}.").font(.geist(15)).foregroundStyle(Wrap.white)
                    Text("Ask it as a follow-up instead, and Limbo can look into it.").font(.geist(13.5)).foregroundStyle(Wrap.label)
                }
                .wrapCard(16)
            }
        }
    }

    private func label(_ r: SearchResults) -> String {
        let n = r.hits.count
        let base = n == 1 ? "1 sentence" : "\(n) sentences"
        return r.partial ? "\(base) with some of your words" : "\(base) in the pages we read"
    }

    private func row(_ h: SearchHit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(Wrap.source(h.source.kind)).frame(width: 7, height: 7)
                Text(h.source.name).font(.geist(13.5, .semibold)).foregroundStyle(Wrap.white).lineLimit(1)
                if h.source.ref.isEmpty {
                    Text("Read, not quoted").font(.geist(12)).foregroundStyle(Wrap.label)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Wrap.label)
            }
            Text(marked(h.sentence)).font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2)
                .multilineTextAlignment(.leading)
                .lineLimit(5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(14)
    }

    /// The sentence with the words that matched in bold white.
    private func marked(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        let qs = Search.queryWords(query)
        guard !qs.isEmpty, let re = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}]+") else { return a }
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s), Search.matches(String(s[r]), qs),
                  let ar = Range(r, in: a) else { continue }
            a[ar].foregroundColor = Wrap.white
            a[ar].inlinePresentationIntent = .stronglyEmphasized
        }
        return a
    }
}
