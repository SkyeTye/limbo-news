import ActivityKit
import Foundation
import UIKit

/// The lock screen and Dynamic Island for running checks, kept up to date by the app while it is open.
/// (Updates while the app is closed need the server to send them by push: a later step.)
@MainActor
enum LiveCheck {
    private static func activity(_ id: String) -> Activity<CheckActivityAttributes>? {
        Activity<CheckActivityAttributes>.activities.first { $0.attributes.checkID == id }
    }

    private static var orbs: [String: Data] = [:]
    /// Checks whose Live Activity is being started, so two quick syncs don't start two.
    private static var starting: Set<String> = []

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
            guard a.content.state != state else { return }
            Task {
                if running {
                    await a.update(ActivityContent(state: state, staleDate: nil))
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
        _ = try? Activity.request(attributes: attrs, content: ActivityContent(state: state, staleDate: nil), pushType: nil)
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
