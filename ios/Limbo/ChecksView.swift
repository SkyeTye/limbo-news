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
        } catch let e as APIError {
            if !e.signedOut { error = e.message }
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

struct ChecksView: View {
    @EnvironmentObject private var session: Session
    @StateObject private var model = ChecksModel()
    @State private var path: [String] = []
    @State private var query = ""
    @State private var adding = false

    private var shown: [CheckSummary] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return model.checks }
        return model.checks.filter { "\($0.claim) \($0.creator) \($0.result)".lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                Ink.page.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        content
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 110)
                }
                .refreshable { await reload() }
                bottomBar
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                CheckView(checkID: id, open: { path.append($0) })
            }
        }
        .task {
            #if DEBUG
            if let id = Demo.arg("demoOpen") { path.append(id) }
            if Demo.arg("demoAdd") != nil { adding = true }
            #endif
            await reload()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: model.checks.contains(where: \.running) ? 5_000_000_000 : 30_000_000_000)
                await model.load()
            }
        }
        .sheet(isPresented: $adding) {
            NewCheckSheet { id in
                adding = false
                Task { await reload() }
                path.append(id)
            }
            .environmentObject(session)
        }
    }

    private func reload() async {
        async let a: Void = model.load()
        async let b: Void = session.refresh()
        _ = await (a, b)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LimboMark(size: 26)
                Text("Checks")
                    .font(.geist(34, .bold))
                    .tracking(-0.7)
                    .foregroundStyle(Ink.text)
                Spacer()
                Menu {
                    if !session.name.isEmpty { Text("Signed in as \(session.name)") }
                    Button("Sign out", role: .destructive) { session.signOut() }
                } label: {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(Ink.muted)
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal, 6)
            if let left = session.checksLeft, left <= 3 {
                Text(left == 0 ? "No checks left today. Everyone testing shares one daily limit." :
                        "\(left) \(left == 1 ? "check" : "checks") left today. Everyone testing shares one daily limit.")
                    .font(.geist(13))
                    .foregroundStyle(Ink.amber)
                    .padding(.horizontal, 8)
            }
        }
    }

    @ViewBuilder private var content: some View {
        let live = shown.filter(\.running)
        let today = shown.filter { !$0.running && When.isToday($0.created) }
        let earlier = shown.filter { !$0.running && !When.isToday($0.created) }
        if let error = model.error, model.checks.isEmpty {
            Text(error)
                .font(.geist(15))
                .foregroundStyle(Ink.muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
        } else if model.loaded && shown.isEmpty {
            Text(query.isEmpty ? "No checks yet. Share a TikTok or Instagram video to Limbo, or tap + and paste a link." : "Nothing matches that.")
                .font(.geist(15))
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 8)
        }
        if !live.isEmpty {
            MonoLabel("Checking now").padding(.horizontal, 8)
            ForEach(live) { c in
                Button { path.append(c.id) } label: { LiveCard(check: c) }.buttonStyle(.plain)
            }
        }
        if !today.isEmpty {
            MonoLabel("Today").padding(.horizontal, 8)
            ForEach(today) { c in
                Button { path.append(c.id) } label: { TodayCard(check: c) }.buttonStyle(.plain)
            }
        }
        if !earlier.isEmpty {
            MonoLabel("Earlier").padding(.horizontal, 8)
            VStack(spacing: 0) {
                ForEach(Array(earlier.enumerated()), id: \.element.id) { i, c in
                    Button { path.append(c.id) } label: { EarlierRow(check: c) }.buttonStyle(.plain)
                    if i < earlier.count - 1 { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
                }
            }
            .background(Color(red: 20 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim)
                TextField("", text: $query, prompt: Text("Search checks, creators").foregroundColor(Ink.dim))
                    .font(.geist(15))
                    .foregroundStyle(Ink.text)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 18)
            .frame(height: 52)
            .glass(26)
            Button { adding = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Ink.text)
                    .frame(width: 52, height: 52)
                    .glass(26)
            }
            .accessibilityLabel("Check something new")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
}

/// A check that's still running, with the three-stage track.
struct LiveCard: View {
    let check: CheckSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Stamp(checkID: check.id, frame: check.frame, platform: check.platform, creator: check.creator, width: 40)
                VStack(alignment: .leading, spacing: 4) {
                    MonoLabel(check.status == "queued" ? "Waiting" : "Checking")
                    Text(check.claim)
                        .font(.geist(16, .semibold))
                        .foregroundStyle(Ink.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            PulsingTrack(stage: check.stage)
            if !check.step.isEmpty {
                Text(check.step)
                    .font(.geist(13))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(24)
    }
}

/// The stage track with the current segment breathing, so it never suggests a total it doesn't know.
struct PulsingTrack: View {
    let stage: Int

    var body: some View {
        TimelineView(.animation) { t in
            let phase = (sin(t.date.timeIntervalSinceReferenceDate * 2.4) + 1) / 2
            StageTrack(stage: stage, labels: true, pulse: phase)
        }
    }
}

struct TodayCard: View {
    let check: CheckSummary

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Ink.lilacSoft, Ink.sky], startPoint: .leading, endPoint: .trailing)
                .frame(height: 4)
                .opacity(check.status == "error" ? 0.25 : 1)
            HStack(alignment: .top, spacing: 12) {
                Stamp(checkID: check.id, frame: check.frame, platform: check.platform, creator: check.creator, width: 46)
                VStack(alignment: .leading, spacing: 5) {
                    MonoLabel("\(Platform.name(check.platform)) · \(When.time(check.created))")
                    Text(check.claim)
                        .font(.geist(16, .semibold))
                        .foregroundStyle(Ink.text)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                    if !check.result.isEmpty {
                        Text(check.result)
                            .font(.geist(13))
                            .foregroundStyle(Ink.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(24)
    }
}

struct EarlierRow: View {
    let check: CheckSummary

    var body: some View {
        HStack(spacing: 12) {
            Stamp(checkID: check.id, frame: check.frame, platform: check.platform, creator: check.creator, width: 36, shadow: false)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(When.short(check.created).uppercased()) · \(check.creator.isEmpty ? Platform.name(check.platform) : check.creator)")
                    .font(.mono(11))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
                Text(check.claim)
                    .font(.geist(14.5, .medium))
                    .foregroundStyle(Ink.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// Paste a link to start a check (sharing from TikTok comes in the next build).
struct NewCheckSheet: View {
    var opened: (String) -> Void
    @EnvironmentObject private var session: Session
    @State private var link = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Check something")
                .font(.geist(22, .semibold))
                .foregroundStyle(Ink.text)
            Text("Paste a TikTok, Instagram or YouTube link.")
                .font(.geist(15))
                .foregroundStyle(Ink.muted)
            HStack(spacing: 8) {
                TextField("", text: $link, prompt: Text("Paste a link").foregroundColor(Ink.muted))
                    .font(.geist(15))
                    .foregroundStyle(Ink.text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Paste") { link = UIPasteboard.general.string ?? link }
                    .font(.geist(14, .medium))
                    .foregroundStyle(Ink.text)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .glass(16)
            if let left = session.checksLeft {
                Text(left == 0 ? "No checks left today." : "\(left) \(left == 1 ? "check" : "checks") left today, shared by everyone testing.")
                    .font(.geist(13))
                    .foregroundStyle(left <= 3 ? Ink.amber : Ink.muted)
            }
            if let error {
                Text(error).font(.geist(14)).foregroundStyle(Ink.rose)
            }
            Spacer()
            Button {
                Task { await start() }
            } label: {
                Text(busy ? "Starting" : "Check it")
                    .font(.geist(17, .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(link.isEmpty || busy ? Ink.gray : Ink.text)
                    .foregroundStyle(link.isEmpty || busy ? Ink.muted : Ink.page)
                    .clipShape(Capsule())
            }
            .disabled(link.isEmpty || busy)
        }
        .padding(22)
        .presentationDetents([.medium])
        .presentationBackground(Ink.card)
    }

    private func start() async {
        busy = true
        error = nil
        do {
            let out = try await LimboAPI.post("/api/check", ["url": link, "via": "app", "pipeline": "0.7"])
            await session.refresh()
            opened(out["id"].string)
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}
