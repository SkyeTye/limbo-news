import SwiftUI
import UIKit

/// A check that's still running: a plain look behind the curtain, not the presentable version.
/// While it reads the video, the cover scans. Then: the parts it's checking, the documents that
/// would settle them (the north star) and how it's trying to get each, and every page it has opened.
/// Where it started stays hidden until the check is done, so it never shows a guess that changes.
struct CurtainScreen: View {
    let check: CheckDetail
    /// The check is done and waiting for you: show the button.
    var ready = false
    var seeFindings: () -> Void = {}
    @Environment(\.openURL) private var openURL

    private var docs: [SettleDoc] { check.liveDocs.filter { !$0.name.isEmpty } }
    private var opened: [Looked] { check.looking.reversed() }
    private var reading: Bool { check.running && !check.foundClaim }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if reading { scanning } else { claimCard }
            if !check.planParts.isEmpty { partsCard }
            if !docs.isEmpty { aimingCard }
            if !opened.isEmpty { openedCard }
            if ready {
                Button(action: seeFindings) {
                    Text("See what it found").font(.geist(16, .semibold)).foregroundStyle(Wrap.ink)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(Wrap.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.3), value: check.looking.count)
        .animation(.easeInOut(duration: 0.3), value: ready)
    }

    /// Reading the video: the cover, with the scan going over it.
    private var scanning: some View {
        ZStack {
            if check.thumb != nil {
                CoverThumb(checkID: check.id, name: check.thumb, width: 160, height: 224, radius: 18)
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.06))
                Text(Platform.name(check.platform)).font(.archivo(17, wide: true)).foregroundStyle(Wrap.white)
            }
            ScanLine()
        }
        .frame(width: 160, height: 224)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
        .accessibilityLabel("Reading the video")
    }

    private var claimCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            WrapLabel("Checking")
            Text("\u{201C}\(check.claim)\u{201D}").font(.geist(15, .medium)).foregroundStyle(Wrap.white)
                .fixedSize(horizontal: false, vertical: true)
            Text([handle(check.creator), Platform.name(check.platform)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.geist(12)).foregroundStyle(Wrap.label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(14)
    }

    private var partsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapLabel("The parts")
            ForEach(check.planParts) { p in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: p.result.isEmpty ? "circle" : "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(p.result.isEmpty ? Wrap.label : Color(hex: 0xA6F0B4))
                    Text(p.question).font(.geist(14)).foregroundStyle(Wrap.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(14)
    }

    /// The north star: the documents that would settle it, and how it's going after each.
    private var aimingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel("Aiming for")
            ForEach(docs) { d in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(d.name).font(.geist(14.5, .semibold)).foregroundStyle(Wrap.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(d.statusName.isEmpty ? "Looking" : d.statusName)
                            .font(.mono(10.5, .medium)).foregroundStyle(d.status == "found" ? Color(hex: 0xA6F0B4) : Wrap.label)
                    }
                    let how = d.status == "found" ? d.wouldShow : (d.howToGet.isEmpty ? d.reason : d.howToGet)
                    let line = [d.holder.isEmpty ? "" : "Held by \(d.holder).", how].filter { !$0.isEmpty }.joined(separator: " ")
                    if !line.isEmpty {
                        Text(line).font(.geist(13)).foregroundStyle(Wrap.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(14)
    }

    /// Every page it has opened, newest first.
    private var openedCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            WrapLabel("Opened \(opened.count)").padding(.bottom, 6)
            ForEach(opened) { l in
                Button { if let u = URL(string: l.url) { openURL(u) } } label: {
                    HStack(spacing: 8) {
                        Text(l.site.isEmpty ? (URL(string: l.url)?.host ?? l.url) : l.site)
                            .font(.geist(13.5)).foregroundStyle(Wrap.white).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(l.phase == "true" ? "FACTS" : "ORIGIN").font(.mono(10)).foregroundStyle(Wrap.label)
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(14)
    }
}

/// A finished check, the first time you open it: what it found, one card at a time, then the check page.
struct RevealScreen: View {
    let check: CheckDetail
    let look: CheckLook
    var done: () -> Void
    @State private var at = 0
    /// How far your finger has pulled the cards sideways (they follow it), and the card width to snap by.
    @State private var drag: CGFloat = 0
    @State private var width: CGFloat = 390
    @State private var settling = false
    /// A slide that's still animating: its step, and a token so a stale finish is ignored once a quick swipe took over.
    @State private var pending = 0
    @State private var moveToken = 0
    @EnvironmentObject private var session: Session
    @AppStorage("limbo.beta.flagging") private var flagging = true
    @State private var flagTarget: FlagTarget?
    @State private var flagged: Set<String> = []

    private enum Beat: Hashable { case claim, started(String), part(Int) }

    private var beats: [Beat] {
        let line = check.started.isEmpty ? check.who : check.started
        return [.claim] + (line.isEmpty ? [] : [.started(line)]) + check.parts.indices.map { .part($0) }
    }

    var body: some View {
        let all = beats
        ZStack {
            CheckBackground(look: look, dim: 0.3)
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("Skip") { done() }
                        .font(.geist(15, .medium)).foregroundStyle(Wrap.white)
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(Wrap.toggle, in: Capsule())
                }
                .padding(.horizontal, 14).padding(.top, 4)
                // The card you're on, with its neighbors just off screen: a drag pulls them along under your finger.
                GeometryReader { g in
                    let w = g.size.width
                    let cur = min(at, all.count - 1)
                    ZStack {
                        ForEach(Array(max(0, cur - 1)...min(all.count - 1, cur + 1)), id: \.self) { i in
                            let x = CGFloat(i - cur) * w + drag
                            card(all[i])
                                .padding(.horizontal, 16)
                                .frame(width: w)
                                .offset(x: x)
                                .opacity(1 - 0.55 * min(1, abs(x) / w))
                                .allowsHitTesting(i == cur)
                        }
                    }
                    .frame(width: w, height: g.size.height)
                    .onAppear { width = w }
                    .onChange(of: w) { _, nw in width = nw }
                }
                // The dots slide with the cards: how lit and wide each one is follows your finger (and the snap after it).
                let progress = CGFloat(at) - drag / max(width, 1)
                HStack(spacing: 6) {
                    ForEach(0..<all.count, id: \.self) { i in
                        let near = max(0, 1 - abs(CGFloat(i) - progress))
                        Capsule().fill(.white.opacity(0.3 + 0.7 * near)).frame(width: 6 + 12 * near, height: 6)
                    }
                }
                .padding(.bottom, 8)
                Text("Tap or swipe").font(.geist(12.5)).foregroundStyle(Wrap.label).padding(.bottom, 24)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { next(all.count) }
        .gesture(DragGesture(minimumDistance: 8)
            .onChanged { v in
                guard !settling, abs(v.translation.width) > abs(v.translation.height) else { return }
                commitPending()  // swiping again mid-slide: finish the last one now, so you can go as fast as you like
                // Past the first card there's nothing to pull in from the left: it gives a little, like a rubber band.
                drag = (at == 0 && v.translation.width > 0) ? v.translation.width * 0.3 : v.translation.width
            }
            .onEnded { v in
                let t = v.translation.width, flung = v.predictedEndTranslation.width
                if t < -width * 0.25 || (flung < -width * 0.5 && t < 0) { next(all.count) }
                else if at > 0 && (t > width * 0.25 || (flung > width * 0.5 && t > 0)) { back() }
                else { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drag = 0 } }
            })
        .accessibilityAction(named: "Continue") { next(all.count) }
        .accessibilityAction(named: "Back") { back() }
        .sheet(item: $flagTarget) { t in
            FlagSheet(check: check, categories: session.flagCategories, preset: t.name, onSent: { flagged.insert(t.name) })
        }
    }

    private func flagName(_ b: Beat) -> String {
        switch b {
        case .claim: return FlagPart.claim
        case .started: return FlagPart.started
        case .part(let i): return FlagPart.part(i, check.parts[i])
        }
    }

    /// Beta testers: a flag in the card's corner, to flag this part as you tap through.
    @ViewBuilder private func flagButton(_ b: Beat) -> some View {
        if session.beta && flagging {
            let name = flagName(b)
            let on = flagged.contains(name)
            Button { flagTarget = FlagTarget(name: name) } label: {
                Image(systemName: on ? "flag.fill" : "flag")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(on ? Wrap.purple : Wrap.label)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? "Flagged" : "Flag this")
            .padding(6)
        }
    }

    private func next(_ count: Int) {
        guard !settling else { return }  // only the last card's exit blocks; it's on its way to the check page
        commitPending()
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        if at + 1 >= count {  // the last card slides away into the check page
            settling = true
            withAnimation(.easeOut(duration: 0.25)) { drag = -width } completion: { done() }
            return
        }
        move(by: 1)
    }

    private func back() {
        guard !settling else { return }
        commitPending()
        guard at > 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        move(by: -1)
    }

    /// Finish the slide from wherever your finger left it, then make the next card the current one (no jump: it's already in place).
    private func move(by step: Int) {
        pending = step
        moveToken += 1
        let token = moveToken
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { drag = -CGFloat(step) * width } completion: {
            if token == moveToken { commitPending() }
        }
    }

    /// Land a slide that's still moving right away (the next card becomes current), so a new swipe or tap starts from it.
    private func commitPending() {
        guard pending != 0 else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { at += pending; drag = 0 }
        pending = 0
    }

    @ViewBuilder private func card(_ b: Beat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch b {
            case .claim:
                WrapLabel(handle(check.creator).isEmpty ? "The claim" : handle(check.creator))
                Text("\u{201C}\(check.claim)\u{201D}")
                    .font(.archivo(check.claim.count > 140 ? 21 : 25)).foregroundStyle(Wrap.white)
            case .started(let line):
                WrapLabel("Where it started")
                Text(line).font(.archivo(24)).foregroundStyle(look.verdict)
            case .part(let i):
                let p = check.parts[i]
                let (word, color) = Wrap.result(p.result)
                WrapLabel(check.parts.count == 1 ? "The part we checked" : "Part \(i + 1) of \(check.parts.count)")
                Text(p.question).font(.geist(17, .semibold)).foregroundStyle(Wrap.white)
                Chip(text: word, color: color)
                if !p.line.isEmpty {
                    Text(p.line).font(.archivo(21)).foregroundStyle(look.verdict)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 22).fill(Wrap.ink.opacity(0.72)))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .overlay(alignment: .topTrailing) { flagButton(b) }
    }
}

/// The one record of which answers you've seen. It decides both the unread glow on the Checks page and whether the
/// cards play when a check opens, so the two always agree, however the check was opened.
///   Unseen: glows, and opening it plays the cards. Leaving before the last card keeps it unseen.
///   Seen: from the end of the cards, or from opening a finished check that has no cards.
///   A check that runs again (Dig deeper, Finish) is unseen until its new answer is.
/// Kept as one string so list rows update the moment it changes (@AppStorage).
enum Seen {
    static let key = "seenChecks"
    private static var all: [String] {
        get { (UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",").map(String.init) }
        set { UserDefaults.standard.set(newValue.suffix(1000).joined(separator: ","), forKey: key) }
    }

    static func has(_ id: String) -> Bool { all.contains(id) }
    static func has(_ id: String, in list: String) -> Bool { list.split(separator: ",").contains { $0 == id } }

    static func add(_ ids: [String]) {
        let now = all, new = ids.filter { !now.contains($0) }
        if !new.isEmpty { all = now + new }
    }

    static func remove(_ ids: [String]) {
        let now = all, kept = now.filter { !ids.contains($0) }
        if kept.count != now.count { all = kept }
    }

    /// Cards you'd tapped through used to be kept in a second list that could disagree. Seen in either means seen.
    static func mergeOldList() {
        guard let old = UserDefaults.standard.stringArray(forKey: "revealedChecks") else { return }
        add(old)
        UserDefaults.standard.removeObject(forKey: "revealedChecks")
    }

    /// The first time the list loads: everything already finished counts as seen, so only new answers glow.
    static func seedOnce(_ ids: [String]) {
        guard !UserDefaults.standard.bool(forKey: "seenSeeded") else { return }
        add(ids)
        UserDefaults.standard.set(true, forKey: "seenSeeded")
    }
}

/// Where the next result will land: the bottom edge of the work drifts down and up, gently.
struct DriftEdge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var low = false

    var body: some View {
        Color.clear
            .frame(height: low ? 18 : 6)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { low = true }
            }
            .accessibilityHidden(true)
    }
}

/// A document that would settle a part, under that part. Its status shows once the research reaches it.
struct DocLine: View {
    let doc: SettleDoc

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "doc.text").font(.system(size: 11, weight: .medium)).foregroundStyle(Wrap.label)
            Text(doc.name).font(.geist(13.5)).foregroundStyle(Wrap.body).lineLimit(2)
            Spacer(minLength: 6)
            if !doc.status.isEmpty && doc.status != "not_looked" {
                let (word, color) = Wrap.docStatus(doc.status)
                Chip(text: word, color: color)
            }
        }
        .padding(.leading, 2)
    }
}

/// What the research is reading, in a box that never grows past about two and a half rows.
/// Each new page pushes the older ones up; you can scroll back inside it.
struct ReadingBox: View {
    let items: [Looked]
    let receipts: [SourceItem]

    private func quote(_ l: Looked) -> String {
        receipts.first { !$0.url.isEmpty && ($0.url == l.url || $0.url.contains(l.site)) }?.quote ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapLabel("What we've read")
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { l in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(l.site).font(.geist(14, .semibold)).foregroundStyle(Wrap.white).lineLimit(1)
                                let q = quote(l)
                                if !q.isEmpty { Text(q).font(.geist(13)).foregroundStyle(Wrap.body).lineLimit(2) }
                            }
                            .id(l.id)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 118)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18)],
                                     startPoint: .top, endPoint: .bottom))
                .onChange(of: items.count) { _, _ in
                    if let last = items.last { withAnimation(.easeOut(duration: 0.4)) { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                .onAppear { if let last = items.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
        .wrapCard(16)
    }
}

/// One stop on the trail back to where a story started.
struct TrailStop: View {
    let title: String
    let note: String
    let kind: String
    let first: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !first {
                Image(systemName: "arrow.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Wrap.off)
                    .frame(width: 16)
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .top, spacing: 12) {
                Circle().fill(kind.isEmpty ? Wrap.white : Wrap.source(kind)).frame(width: 9, height: 9).frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.geist(15, .semibold)).foregroundStyle(Wrap.white).fixedSize(horizontal: false, vertical: true)
                    if !note.isEmpty {
                        Text(note).font(.geist(13)).foregroundStyle(Wrap.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The trail's live end: what the checker is doing right now.
struct TrailNow: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Wrap.off)
                .frame(width: 16).padding(.vertical, 4).accessibilityHidden(true)
            HStack(spacing: 12) {
                PulseDot().frame(width: 16, height: 18)
                Text(text).font(.geist(15, .medium)).foregroundStyle(Wrap.meta)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: text)
                Spacer(minLength: 0)
            }
        }
    }
}

/// A source the research is reading, newest first.
struct ReadRow: View {
    let source: SourceItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(Wrap.source(source.kind)).frame(width: 7, height: 7)
                Text(source.name).font(.geist(14, .semibold)).foregroundStyle(Wrap.white).lineLimit(1)
                Spacer(minLength: 0)
                if !source.kindName.isEmpty { Text(source.kindName).font(.geist(11.5)).foregroundStyle(Wrap.label) }
            }
            Text(source.quote).font(.geist(13.5)).foregroundStyle(Wrap.body).lineLimit(2)
                .padding(.leading, 15)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Names joined by arrows, wrapping onto new lines: the trail back to where a story started.
/// The last name (the start) is in the check's accent.
struct SourceChain: View {
    let names: [String]
    var accent: Color = Wrap.purple

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 8) {
            ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                HStack(spacing: 6) {
                    if i > 0 { Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Wrap.off) }
                    Text(n)
                        .font(.geist(13.5, i == names.count - 1 ? .semibold : .medium))
                        .foregroundStyle(i == names.count - 1 ? accent : Wrap.white)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.07), in: Capsule())
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Traced back: " + names.joined(separator: ", then "))
    }
}

/// Lays children left to right, wrapping to a new line when they run out of room.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width { y += line + lineSpacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX { y += line + lineSpacing; x = bounds.minX; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// A step in a checking screen: done (check), now (pulsing), or next (dim).
struct StepLine: View {
    enum Phase { case done, now, next }
    let text: String
    var detail = ""
    let state: Phase

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(hex: 0xA6F0B4))
                case .now: PulseDot()
                case .next: Circle().strokeBorder(Wrap.off, lineWidth: 1.5).frame(width: 9, height: 9)
                }
            }
            .frame(width: 16, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                if !detail.isEmpty { Text(detail.uppercased()).font(.mono(10.5, .medium)).tracking(1).foregroundStyle(Wrap.label) }
                Text(text)
                    .font(.geist(15, state == .now ? .medium : .regular))
                    .foregroundStyle(state == .next ? Wrap.off : Wrap.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

struct PulseDot: View {
    var color: Color = Wrap.purple
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color, radius: 4)
            .opacity(on ? 1 : 0.35)
            .onAppear {
                guard !reduceMotion else { on = true; return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

/// A light line sweeping down and back up over a picture while it's being read.
struct ScanLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var down = false

    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, Wrap.purple.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
                .offset(y: down ? g.size.height - 20 : -20)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { down = true }
        }
    }
}

/// The stage bar pinned at the bottom while a check runs.
struct StageBar: View {
    let stage: Int
    var color: Color = Wrap.purple

    var body: some View {
        WrapTrack(stage: stage, labels: true, color: color)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)
            .background {
                LinearGradient(stops: [.init(color: Wrap.ink.opacity(0), location: 0),
                                       .init(color: Wrap.ink.opacity(0.97), location: 0.35),
                                       .init(color: Wrap.ink.opacity(1), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
    }
}


/// A section's result, stamped on screen for a moment before the page moves on.
struct ResultStamp: View {
    let text: String
    let accent: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(Wrap.ink)
                .frame(width: 26, height: 26)
                .background(accent, in: Circle())
            Text(text).font(.archivo(18)).foregroundStyle(Wrap.white).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(Wrap.ink.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(accent.opacity(0.6), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// "Tap to continue" with a gentle nudge, under an artifact that waits for you.
struct TapHint: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.tap").font(.system(size: 13, weight: .medium))
            Text("Tap or swipe").font(.geist(13, .medium))
        }
        .foregroundStyle(Wrap.meta)
        .opacity(up ? 1 : 0.55)
        .offset(y: up ? -2 : 1)
        .frame(maxWidth: .infinity)
        .onAppear {
            guard !reduceMotion else { up = true; return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { up = true }
        }
        .accessibilityAddTraits(.isButton)
    }
}
