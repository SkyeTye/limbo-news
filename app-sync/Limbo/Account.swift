import SwiftUI

// MARK: Following (topic subscriptions)

/// One thing you follow. Two sizes for now, until we settle how specific a topic should be:
/// a story (one check's subject, like "LADWP and Oracle billing contract") or a whole topic folder (like "Politics").
struct FollowedTopic: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case story, topic }
    let kind: Kind
    let name: String
    /// The broad topic folder it sits in ("Politics"); for a topic, the same as name.
    let topic: String
    /// The check you followed it from (stories only).
    let checkID: String?
    let since: Date
    var id: String { kind.rawValue + ":" + name.lowercased() }
}

/// What you follow, kept on this phone for now. The updates feed (new documents, mutating posts) is on the roadmap;
/// when it's built, this list moves to the server so it can find updates for you.
@MainActor
final class Following: ObservableObject {
    static let shared = Following()
    @Published private(set) var items: [FollowedTopic] = []
    private let key = "limbo.following.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([FollowedTopic].self, from: data) { items = saved }
    }

    func isFollowing(_ id: String) -> Bool { items.contains { $0.id == id } }

    func toggle(_ t: FollowedTopic) {
        if isFollowing(t.id) { items.removeAll { $0.id == t.id } } else { items.insert(t, at: 0) }
        save()
    }

    func remove(_ id: String) { items.removeAll { $0.id == id }; save() }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// The Follow button on a check: choose this story, or its whole topic.
struct FollowButton: View {
    let check: CheckDetail
    @ObservedObject private var following = Following.shared
    @State private var note: String?

    private var story: FollowedTopic? {
        let name = check.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return FollowedTopic(kind: .story, name: name, topic: check.topic, checkID: check.id, since: Date())
    }
    private var topic: FollowedTopic? {
        check.topic == "Other" || check.topic.isEmpty ? nil
            : FollowedTopic(kind: .topic, name: check.topic, topic: check.topic, checkID: nil, since: Date())
    }
    private var on: Bool { [story, topic].compactMap { $0 }.contains { following.isFollowing($0.id) } }

    var body: some View {
        if story != nil || topic != nil { button }
    }

    private var button: some View {
        VStack(spacing: 6) {
            Menu {
                if let story { option(story, "This story: \(story.name)") }
                if let topic { option(topic, "All of \(topic.name)") }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: on ? "bell.fill" : "bell").font(.system(size: 13, weight: .semibold))
                    Text(on ? "Following" : "Stay updated").font(.geist(14, .semibold))
                }
                .foregroundStyle(on ? Wrap.ink : Wrap.white)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(on ? Wrap.purple : Wrap.toggle, in: Capsule())
                .overlay(Capsule().stroke(Wrap.white.opacity(on ? 0 : 0.35), lineWidth: 1))
            }
            .accessibilityHint("Follow this story or its topic for new documents and changing claims")
            if let note {
                Text(note).font(.geist(12)).foregroundStyle(Wrap.label).multilineTextAlignment(.center)
                    .frame(maxWidth: 170).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }

    private func option(_ t: FollowedTopic, _ title: String) -> some View {
        let isOn = following.isFollowing(t.id)
        return Button(isOn ? "Stop following \(t.kind == .story ? "this story" : t.name)" : title,
                      systemImage: isOn ? "bell.slash" : "bell") {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            withAnimation(.easeOut(duration: 0.2)) {
                following.toggle(t)
                note = isOn ? nil : "Updates will show on Home. Manage them in Account."
            }
            Task { try? await Task.sleep(nanoseconds: 3_500_000_000); withAnimation { note = nil } }
        }
    }
}

// MARK: Account page

/// Account: what you follow, linked social accounts, and settings. Replaces the old gear menu on Checks.
struct AccountPage: View {
    @EnvironmentObject private var session: Session
    @ObservedObject private var following = Following.shared
    var open: (String) -> Void
    @State private var linkingInstagram = false
    @State private var instagram = "" // "@name" when linked
    @State private var confirmSignOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Account").font(.archivo(30, wide: true)).foregroundStyle(Wrap.white)
                    .accessibilityAddTraits(.isHeader).padding(.horizontal, 4)
                followingCard
                linkedCard
                if session.beta { BetaCard(open: open) }
                settingsCard
                Color.clear.frame(height: 20)
            }
            .padding(.horizontal, 14).padding(.top, 6)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $linkingInstagram, onDismiss: { Task { await loadInstagram() } }) { InstagramLinkSheet() }
        .confirmationDialog("Sign out of Limbo?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { session.signOut() }
            Button("Cancel", role: .cancel) {}
        }
        .task { await loadInstagram() }
    }

    private var followingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel("Following")
            if following.items.isEmpty {
                Text("Tap Stay updated on any check to follow that story or its topic. New documents and changing claims will show up on Home.")
                    .font(.geist(14)).foregroundStyle(Wrap.body).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(following.items) { t in
                    HStack(spacing: 10) {
                        Button { if let id = t.checkID { open(id) } } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.geist(15)).foregroundStyle(Wrap.white).multilineTextAlignment(.leading)
                                Text(t.kind == .story ? "Story · \(t.topic)" : "Whole topic")
                                    .font(.geist(12)).foregroundStyle(Wrap.label)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .allowsHitTesting(t.checkID != nil)
                        Button { withAnimation { following.remove(t.id) } } label: {
                            Text("Unfollow").font(.geist(13, .semibold)).foregroundStyle(Wrap.meta)
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(Wrap.toggle, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("Updates for what you follow are coming to Home.")
                    .font(.geist(12)).foregroundStyle(Wrap.label)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(18)
    }

    private var linkedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel("Linked accounts")
            row("Instagram", instagram.isEmpty ? "Not linked" : instagram, icon: "paperplane") { linkingInstagram = true }
            row("TikTok", "Coming later", icon: "music.note", action: nil)
            Text("Share a post to Limbo in a DM and the check lands here.")
                .font(.geist(12)).foregroundStyle(Wrap.label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(18)
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel("Settings")
            if !session.name.isEmpty { row("Signed in as", session.name, icon: "person", action: nil) }
            if let left = session.checksLeft {
                row("Checks left today", "\(left)", icon: "clock", action: nil)
            }
            Button { confirmSignOut = true } label: {
                Text("Sign out").font(.geist(15, .semibold)).foregroundStyle(Color(hex: 0xFF8A8A))
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(18)
    }

    private func row(_ title: String, _ value: String, icon: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(Wrap.label).frame(width: 20)
                Text(title).font(.geist(15)).foregroundStyle(Wrap.white)
                Spacer()
                Text(value).font(.geist(14)).foregroundStyle(Wrap.meta).lineLimit(1)
                if action != nil { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Wrap.label) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(action != nil)
    }

    private func loadInstagram() async {
        guard let s = try? await LimboAPI.get("/api/app/instagram") else { return }
        let u = s["username"].string
        instagram = s["linked"].bool ? (u.isEmpty ? "Linked" : "@\(u)") : ""
    }
}

// MARK: Beta testers: flags and the research rework workspace

/// What a beta tester can say feels off. The list comes from the server (/api/app/me), so it can change without an update.
struct FlagCategory: Identifiable, Hashable {
    let key: String
    let label: String
    var id: String { key }
}

/// Beta section of Account: the flag switch, and the way into the research rework workspace.
struct BetaCard: View {
    @EnvironmentObject private var session: Session
    @AppStorage("limbo.beta.flagging") private var flagging = true
    var open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WrapLabel("Beta tester")
            Toggle(isOn: $flagging) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Flag what feels off").font(.geist(15)).foregroundStyle(Wrap.white)
                    Text("Adds Flag something off to every check's ⋯ menu.").font(.geist(12)).foregroundStyle(Wrap.label)
                }
            }
            .tint(Wrap.purple)
            if session.rework {
                Button { open(ReworkRoute.hub) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "flask").font(.system(size: 14, weight: .medium)).foregroundStyle(Wrap.label).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Research rework").font(.geist(15)).foregroundStyle(Wrap.white)
                            Text("The test cases and your own research").font(.geist(12)).foregroundStyle(Wrap.label)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Wrap.label)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(18)
    }
}

/// Names for the parts of a check a tester can flag, shared by the reveal cards and the flag sheet.
enum FlagPart {
    static let claim = "The claim"
    static let started = "Where it started"
    static let answer = "The answer"
    static let sources = "Sources"
    static func part(_ i: Int, _ p: PartResult) -> String { "Part \(i + 1): \(p.question)" }
    static func all(_ check: CheckDetail) -> [String] {
        [claim, started, answer] + check.parts.enumerated().map { part($0.offset, $0.element) } + [sources]
    }
}

/// One thing to flag from a reveal card.
struct FlagTarget: Identifiable { let name: String; var id: String { name } }

/// Flag a check: one part from a reveal card (preset), or any number of parts after it's done.
/// No part picked means the whole check. Each part picked is saved as its own flag.
struct FlagSheet: View {
    let check: CheckDetail
    let categories: [FlagCategory]
    var preset: String? = nil
    var onSent: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<String> = []
    @State private var parts: Set<String> = []
    @State private var note = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?

    private var empty: Bool { picked.isEmpty && note.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MonoLabel(preset ?? "Flag something off")
                if sent {
                    Text("Thanks. It's flagged.").font(.geist(21, .semibold)).foregroundStyle(Ink.text)
                    Text("It goes into the research rework so this kind of miss gets fixed.")
                        .font(.geist(15)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("What seems wrong?").font(.geist(21, .semibold)).foregroundStyle(Ink.text)
                    FlowChips(items: categories, picked: $picked)
                    if preset == nil {
                        Text("Which parts? Pick any. None means the whole check.")
                            .font(.geist(13, .semibold)).foregroundStyle(Ink.muted).padding(.top, 4)
                        FlowChips(items: FlagPart.all(check).map { FlagCategory(key: $0, label: $0) }, picked: $parts)
                    }
                    TextField("A note, if it helps (optional)", text: $note, axis: .vertical)
                        .font(.geist(15)).foregroundStyle(Ink.text).lineLimit(2...6)
                        .padding(12)
                        .background(Ink.stamp, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if let error { Text(error).font(.geist(13)).foregroundStyle(Ink.rose) }
                    Button { Task { await send() } } label: {
                        Group { if sending { ProgressView().tint(Ink.page) } else { Text("Flag it") } }
                            .font(.geist(15, .semibold)).foregroundStyle(Ink.page)
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .background(Capsule().fill(Ink.text))
                    }
                    .disabled(sending || empty)
                    .opacity(empty ? 0.5 : 1)
                }
            }
            .padding(.horizontal, 18).padding(.top, 24).padding(.bottom, 20)
        }
        .presentationDetents(preset == nil ? [.large] : [.medium, .large])
        .presentationBackground(Ink.card)
        .presentationDragIndicator(.visible)
    }

    private func send() async {
        sending = true; error = nil
        defer { sending = false }
        // Keep the parts in the check's order.
        let targets: [String] = preset.map { [$0] } ?? (parts.isEmpty ? [""] : FlagPart.all(check).filter { parts.contains($0) })
        do {
            for t in targets {
                _ = try await LimboAPI.post("/api/check/\(check.id)/flag", ["categories": Array(picked), "part": t, "note": note])
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onSent?()
            withAnimation { sent = true }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Tappable chips that wrap onto new lines.
private struct FlowChips: View {
    let items: [FlagCategory]
    @Binding var picked: Set<String>

    var body: some View {
        WrapLayout(spacing: 8) {
            ForEach(items) { c in
                let on = picked.contains(c.key)
                Button {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    if on { picked.remove(c.key) } else { picked.insert(c.key) }
                } label: {
                    Text(c.label).font(.geist(14, on ? .semibold : .regular))
                        .foregroundStyle(on ? Ink.page : Ink.text)
                        .padding(.horizontal, 14).frame(height: 36)
                        .background(Capsule().fill(on ? Ink.lilac : Ink.stamp))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Left-to-right layout that wraps, for chips.
private struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// The workspace lives in the main navigation stack, under these names.
enum ReworkRoute {
    static let hub = "rework"
    static func caseID(_ id: String) -> String { "rework:" + id }
    static func parse(_ s: String) -> String? { s.hasPrefix("rework:") ? String(s.dropFirst(7)) : nil }
}

struct ReworkField: Identifiable, Equatable {
    let key: String, label: String, prompt: String
    var id: String { key }
}

struct ReworkCase: Identifiable, Equatable {
    struct Linked: Equatable { let id: String, url: String, creator: String }
    let id: String, type: String, title: String, why: String
    let checks: [Linked]
    var answers: [String: String]
    let filled: Int

    init(_ j: JSON) {
        id = j["id"].string; type = j["type"].string; title = j["title"].string; why = j["why"].string
        checks = j["checks"].array.map { Linked(id: $0["id"].string, url: $0["url"].string, creator: $0["creator"].string) }
        var a: [String: String] = [:]
        if case .obj(let o) = j["answers"] { for (k, v) in o { a[k] = v.string } }
        answers = a
        filled = j["filled"].int
    }
}

/// The workspace's list of cases, with how far along each one is.
struct ReworkHub: View {
    var open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cases: [ReworkCase] = []
    @State private var fieldCount = 0
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ReworkBack { dismiss() }
                Text("Research rework").font(.archivo(30, wide: true)).foregroundStyle(Wrap.white)
                    .accessibilityAddTraits(.isHeader).padding(.horizontal, 4)
                Text("Research each case yourself first, then open Limbo's check to compare. Everything saves as you type.")
                    .font(.geist(14)).foregroundStyle(Wrap.body).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                if let error { Text(error).font(.geist(13)).foregroundStyle(Ink.rose).padding(.horizontal, 4) }
                ForEach(cases) { c in
                    Button { open(ReworkRoute.caseID(c.id)) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                WrapLabel(c.type)
                                Spacer()
                                Text(c.filled == 0 ? "Not started" : c.filled >= fieldCount ? "Done" : "\(c.filled) of \(fieldCount)")
                                    .font(.geist(12, .semibold)).foregroundStyle(c.filled >= fieldCount && fieldCount > 0 ? Wrap.purple : Wrap.label)
                            }
                            Text(c.title).font(.geist(17, .semibold)).foregroundStyle(Wrap.white).multilineTextAlignment(.leading)
                            Text(c.why).font(.geist(13)).foregroundStyle(Wrap.body).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            ProgressBar(value: fieldCount == 0 ? 0 : Double(c.filled) / Double(fieldCount))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .wrapCard(16)
                    }
                    .buttonStyle(.plain)
                }
                Color.clear.frame(height: 20)
            }
            .padding(.horizontal, 14).padding(.top, 6)
        }
        .background(Wrap.ink.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { Task { await load() } }
    }

    private func load() async {
        do {
            let w = try await LimboAPI.get("/api/rework")
            fieldCount = w["fields"].array.count
            cases = w["cases"].array.map(ReworkCase.init)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Wrap.toggle)
                Capsule().fill(Wrap.purple).frame(width: max(0, min(1, value)) * g.size.width)
            }
        }
        .frame(height: 4)
    }
}

private struct ReworkBack: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                Text("Back").font(.geist(15, .medium))
            }
            .foregroundStyle(Wrap.white)
            .padding(.leading, 12).padding(.trailing, 16).frame(height: 44)
            .background(Wrap.toggle, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 4)
    }
}

/// One case: the video, Limbo's check, and the research form. Saves a moment after you stop typing,
/// keeps a copy on the phone until the server has it, and saves again when you leave.
struct ReworkCaseView: View {
    let caseID: String
    var open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var item: ReworkCase?
    @State private var fields: [ReworkField] = []
    @State private var answers: [String: String] = [:]
    @State private var dirty: Set<String> = []
    @State private var saveTask: Task<Void, Never>?
    @State private var status = ""
    @State private var error: String?

    private var draftKey: String { "limbo.rework.draft." + caseID }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    ReworkBack { Task { await flush() }; dismiss() }
                    Spacer()
                    Text(status).font(.geist(12)).foregroundStyle(status.hasPrefix("Not") ? Ink.rose : Wrap.label)
                        .animation(.easeOut(duration: 0.2), value: status)
                }
                if let item {
                    WrapLabel(item.type).padding(.horizontal, 4)
                    Text(item.title).font(.archivo(24, wide: true)).foregroundStyle(Wrap.white)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                    Text(item.why).font(.geist(14)).foregroundStyle(Wrap.body)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                    links(item)
                    ForEach(fields) { f in field(f) }
                } else if let error {
                    Text(error).font(.geist(14)).foregroundStyle(Ink.rose)
                } else {
                    ProgressView().tint(Wrap.white).frame(maxWidth: .infinity).padding(.top, 40)
                }
                Color.clear.frame(height: 30)
            }
            .padding(.horizontal, 14).padding(.top, 6)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Wrap.ink.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .onDisappear { Task { await flush() } }
        .onChange(of: phase) { _, p in if p != .active { Task { await flush() } } }
    }

    private func links(_ item: ReworkCase) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WrapLabel("The video")
            ForEach(Array(item.checks.enumerated()), id: \.offset) { i, c in
                HStack(spacing: 10) {
                    if let u = URL(string: c.url), !c.url.isEmpty {
                        Button { openURL(u) } label: { chip("Watch\(item.checks.count > 1 ? " \(i + 1)" : "")", icon: "play.fill") }
                    }
                    if c.id.isEmpty {
                        Text("Not checked yet").font(.geist(12)).foregroundStyle(Wrap.label)
                    } else {
                        Button { open(c.id) } label: { chip("Limbo's check", icon: "doc.text.magnifyingglass") }
                    }
                    Spacer(minLength: 0)
                    if !c.creator.isEmpty { Text(c.creator).font(.geist(12)).foregroundStyle(Wrap.label).lineLimit(1) }
                }
            }
            Text("Open Limbo's check after your own research, so it doesn't steer you.")
                .font(.geist(12)).foregroundStyle(Wrap.label).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(16)
    }

    private func chip(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title).font(.geist(13, .semibold))
        }
        .foregroundStyle(Wrap.white).padding(.horizontal, 12).frame(height: 34)
        .background(Wrap.toggle, in: Capsule())
        .overlay(Capsule().stroke(Wrap.white.opacity(0.25), lineWidth: 1))
    }

    private func field(_ f: ReworkField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapLabel(f.label)
            Text(f.prompt).font(.geist(13)).foregroundStyle(Wrap.label).fixedSize(horizontal: false, vertical: true)
            TextField("", text: binding(f.key), axis: .vertical)
                .font(.geist(15)).foregroundStyle(Wrap.white).lineLimit(3...30)
                .padding(12)
                .background(Wrap.toggle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(16)
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { answers[key] ?? "" }, set: { v in
            answers[key] = v
            dirty.insert(key)
            keepDraft()
            status = "Editing"
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(nanoseconds: 900_000_000)
                if !Task.isCancelled { await flush() }
            }
        })
    }

    /// A copy of unsaved fields on the phone, so nothing is lost if the app closes or the network drops.
    private func keepDraft() {
        let unsaved = answers.filter { dirty.contains($0.key) }
        if unsaved.isEmpty { UserDefaults.standard.removeObject(forKey: draftKey) }
        else { UserDefaults.standard.set(unsaved, forKey: draftKey) }
    }

    @MainActor private func flush() async {
        guard !dirty.isEmpty else { return }
        let keys = dirty
        dirty.removeAll()
        var body: [String: Any] = [:]
        for k in keys { body[k] = answers[k] ?? "" }
        status = "Saving"
        do {
            _ = try await LimboAPI.post("/api/rework/\(caseID)", ["answers": body])
            status = dirty.isEmpty ? "Saved" : "Editing"
            keepDraft()
        } catch {
            dirty.formUnion(keys)
            keepDraft()
            status = "Not saved yet. Kept on this phone."
            saveTask = Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled { await flush() }
            }
        }
    }

    private func load() async {
        do {
            let w = try await LimboAPI.get("/api/rework")
            fields = w["fields"].array.map { ReworkField(key: $0["key"].string, label: $0["label"].string, prompt: $0["prompt"].string) }
            guard let c = w["cases"].array.map(ReworkCase.init).first(where: { $0.id == caseID }) else {
                error = "This case isn't in the workspace anymore."; return
            }
            var a = c.answers
            // Anything typed here that the server never got wins, then goes up.
            if let draft = UserDefaults.standard.dictionary(forKey: draftKey) as? [String: String], !draft.isEmpty {
                for (k, v) in draft { a[k] = v; dirty.insert(k) }
            }
            item = c
            answers = a
            if !dirty.isEmpty { await flush() } else { status = c.filled > 0 ? "Saved" : "" }
        } catch { self.error = error.localizedDescription }
    }
}
