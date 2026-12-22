import SwiftUI

@main
struct LimboApp: App {
    @StateObject private var session = Session()

    init() { Seen.mergeOldList() }

    var body: some Scene {
        WindowGroup {
            Group {
                if session.signedIn {
                    ChecksView()
                } else {
                    SignInView()
                }
            }
            .environmentObject(session)
            .preferredColorScheme(.dark)
            .tint(Ink.text)
        }
    }
}

/// Who is signed in, and how many checks are left today (testers share one daily limit).
@MainActor
final class Session: ObservableObject {
    @Published var signedIn: Bool = {
        #if DEBUG
        if Demo.on { return true }
        #endif
        return LimboAPI.token != nil
    }()
    @Published var name = ""
    @Published var admin = false
    /// Beta testers can flag checks; the research rework workspace shows while it's on.
    @Published var beta = false
    @Published var rework = false
    @Published var flagCategories: [FlagCategory] = []
    @Published var checksToday = 0
    @Published var dailyLimit = 0

    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .limboSignedOut, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.signedIn = false }
        }
    }

    var checksLeft: Int? { dailyLimit > 0 ? max(0, dailyLimit - checksToday) : nil }

    func refresh() async {
        guard let me = try? await LimboAPI.get("/api/app/me") else { return }
        name = me["name"].string
        admin = me["admin"].bool
        beta = me["beta"].bool
        rework = me["rework"].bool
        flagCategories = me["flag_categories"].array.map { FlagCategory(key: $0["key"].string, label: $0["label"].string) }
        checksToday = me["checks_today"].int
        dailyLimit = me["daily_limit"].int
    }

    func signOut() {
        Task { _ = try? await LimboAPI.post("/api/app/signout") }
        LimboAPI.signOut()
    }
}
