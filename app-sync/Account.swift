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
