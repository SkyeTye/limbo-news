import ActivityKit
import Foundation
import UIKit

/// The lock screen and Dynamic Island for running checks. The open app updates them itself; while it's closed the
/// server does, by push (backend/factcheck/push.py), using the token each activity hands over in `listen`.
/// If neither reaches the phone, the activity goes stale and says to open Limbo instead of showing an old step.
@MainActor
enum LiveCheck {
    private static func activity(_ id: String) -> Activity<CheckActivityAttributes>? {
        Activity<CheckActivityAttributes>.activities.first { $0.attributes.checkID == id }
    }

    private static var orbs: [String: Data] = [:]
    /// Checks whose Live Activity is being started, so two quick syncs don't start two.
    private static var starting: Set<String> = []
    /// Checks whose push token is being passed to the server.
    private static var listening: Set<String> = []
    /// When each activity was last updated from here.
    private static var touched: [String: Date] = [:]

    /// The app checks every 5 seconds while it's open, so this much silence means it was closed.
    /// The server's own updates carry a longer limit.
    private static var stale: Date { .now + 90 }

    /// The check's glow, shrunk to a 40 px circle's worth of JPEG for the orb.
    private static func orb(_ look: CheckLook) async -> Data? {
        if let d = orbs[look.checkID] { return d }
        guard let name = look.background, let im = await ImageCache.shared.image(look.checkID, name) else { return nil }
        // the brightest part of a background is its upper middle
        let side = min(im.size.width, im.size.height * 0.5)
        let crop = CGRect(x: (im.size.width - side) / 2, y: im.size.height * 0.18, width: side, height: side)
        let r = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        let small = r.image { _ in
            im.draw(in: CGRect(x: -crop.minX * 40 / side, y: -crop.minY * 40 / side, width: im.size.width * 40 / side, height: im.size.height * 40 / side))
        }
        guard let d = small.jpegData(compressionQuality: 0.6), d.count < 2500 else { return nil }
        orbs[look.checkID] = d
        return d
    }

    /// Called with every running or just-finished check the app sees.
    static func sync(id: String, running: Bool, stage: Int, step: String, claim: String, verdict: String,
                     look: CheckLook, created: Date?) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let existing = activity(id)
        if running, let existing { listen(existing) }
        guard existing != nil || (running && Date().timeIntervalSince(created ?? .distantPast) < 15 * 60) else { return }
        Task { @MainActor in
            let image = await orb(look)
            send(id: id, running: running, created: created, state: CheckActivityAttributes.ContentState(
                stage: running ? min(stage, 2) : 3,
                detail: running ? NowWords.say(step)  : (verdict.isEmpty ? "Done" : verdict),
                claim: claim, verdict: running ? "" : verdict, palette: look.palette, orb: image))
        }
    }

    private static func send(id: String, running: Bool, created: Date?, state: CheckActivityAttributes.ContentState) {
        if let a = activity(id) {
            // The same state is still sent now and then, so it doesn't go stale while the app is open.
            guard a.content.state != state || Date().timeIntervalSince(touched[id] ?? .distantPast) > 40 else { return }
            touched[id] = .now
            Task {
                if running {
                    await a.update(ActivityContent(state: state, staleDate: stale))
                } else {
                    // Done: the verdict shows for a few seconds, then it goes away.
                    await a.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(.now + 8))
                }
            }
            return
        }
        // Start one only for a check that's running and recent (started from this phone just now, or the share sheet).
        guard running, let created, !starting.contains(id) else { return }
        starting.insert(id)
        defer { starting.remove(id) }
        let attrs = CheckActivityAttributes(checkID: id, topic: state.claim, started: created)
        let content = ActivityContent(state: state, staleDate: stale)
        // Without the push entitlement (a free Apple account) asking for a token fails: start one the app updates alone.
        let a = (try? Activity.request(attributes: attrs, content: content, pushType: .token))
            ?? (try? Activity.request(attributes: attrs, content: content, pushType: nil))
        touched[id] = .now
        if let a { listen(a) }
    }

    /// Passes the activity's push token to the server, now and whenever iOS changes it.
    private static func listen(_ a: Activity<CheckActivityAttributes>) {
        let id = a.attributes.checkID
        guard listening.insert(id).inserted else { return }
        Task { @MainActor in
            if let token = a.pushToken { await register(id, token) }  // one from before the app was reopened
            for await token in a.pushTokenUpdates { await register(id, token) }
            listening.remove(id)
        }
    }

    private static func register(_ id: String, _ token: Data) async {
        // People often leave right after starting a check: ask iOS for the few seconds this takes.
        let hold = UIApplication.shared.beginBackgroundTask(withName: "live-token")
        defer { UIApplication.shared.endBackgroundTask(hold) }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        let body: [String: Any] = ["token": token.map { String(format: "%02x", $0) }.joined(),
                                   "bundle": Bundle.main.bundleIdentifier ?? "", "sandbox": sandbox]
        for wait in [0, 2, 6] {
            try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            if (try? await LimboAPI.post("/api/check/\(id)/live", body)) != nil { return }
        }
    }

    /// Called with the whole Checks list. Catches up every check that still has a Live Activity, however old,
    /// and clears any whose check is gone (cancelled, archived or deleted).
    static func sync(all checks: [CheckSummary]) {
        for c in checks where c.running || activity(c.id) != nil { sync(c) }
        let known = Set(checks.map(\.id))
        for a in Activity<CheckActivityAttributes>.activities
        where !known.contains(a.attributes.checkID) && Date().timeIntervalSince(a.attributes.started) > 60 {
            end(a.attributes.checkID)
        }
    }

    /// The check was cancelled: the Live Activity goes away now.
    static func end(_ id: String) {
        guard let a = activity(id) else { return }
        Task { await a.end(nil, dismissalPolicy: .immediate) }
    }

    static func sync(_ c: CheckSummary) {
        sync(id: c.id, running: c.running, stage: c.stage, step: c.step, claim: c.running && c.claim == "Reading the video" ? "" : c.claim,
             verdict: c.failed ? "Check stopped" : (c.noClaim ? "Nothing to check" : c.result), look: c.look, created: c.created)
    }

    static func sync(_ c: CheckDetail) {
        sync(id: c.id, running: c.running, stage: c.stage, step: c.step, claim: c.foundClaim ? c.claim : "", verdict: c.status == "error" ? "Check stopped" : (c.noClaim.isEmpty ? c.headline : "Nothing to check"),
             look: c.look, created: c.created)
    }
}
