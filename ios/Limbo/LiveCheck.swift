import ActivityKit
import Foundation

/// The lock screen and Dynamic Island for running checks, kept up to date by the app while it is open.
/// (Updates while the app is closed need the server to send them by push: a later step.)
@MainActor
enum LiveCheck {
    private static func activity(_ id: String) -> Activity<CheckActivityAttributes>? {
        Activity<CheckActivityAttributes>.activities.first { $0.attributes.checkID == id }
    }

    /// Called with every running or just-finished check the app sees.
    static func sync(id: String, running: Bool, stage: Int, step: String, claim: String, verdict: String,
                     palette: [String], created: Date?) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = CheckActivityAttributes.ContentState(
            stage: running ? min(stage, 2) : 3,
            detail: running ? (step.isEmpty ? "Getting started" : step) : (verdict.isEmpty ? "Done" : verdict),
            claim: claim, verdict: running ? "" : verdict, palette: palette)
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
        guard running, let created, Date().timeIntervalSince(created) < 15 * 60 else { return }
        let attrs = CheckActivityAttributes(checkID: id, topic: claim, started: created)
        _ = try? Activity.request(attributes: attrs, content: ActivityContent(state: state, staleDate: nil), pushType: nil)
    }

    static func sync(_ c: CheckSummary) {
        sync(id: c.id, running: c.running, stage: c.stage, step: c.step, claim: c.running && c.claim == "Reading the video" ? "" : c.claim,
             verdict: c.failed ? "Check stopped" : (c.noClaim ? "Nothing to check" : c.result), palette: c.look.palette, created: c.created)
    }

    static func sync(_ c: CheckDetail) {
        sync(id: c.id, running: c.running, stage: c.stage, step: c.step, claim: c.claim, verdict: c.status == "error" ? "Check stopped" : (c.noClaim.isEmpty ? c.headline : "Nothing to check"),
             palette: c.look.palette, created: c.created)
    }
}
