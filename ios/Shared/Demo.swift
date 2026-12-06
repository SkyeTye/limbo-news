import Foundation

#if DEBUG
/// Debug builds only: launched with -demo, the app runs on sample data (Limbo/Demo) instead of the live site,
/// so every screen can be walked through on the simulator. A running sample check moves one stage every 6 seconds.
/// Other launch arguments open a screen: -demoOpen <check id>, -demoSide evidence, -demoSource <ref>,
/// -demoScroll end, -demoAdd YES, -demoFocus YES. Sample checks: demo-run (moves), demo-done, demo-old,
/// demo-error (stopped), demo-closed (couldn't open), demo-nothing (nothing to check), demo-watch (watching the video).
enum Demo {
    static let on = ProcessInfo.processInfo.arguments.contains("-demo")
    static let started = Date()

    static func arg(_ key: String) -> String? {
        let v = UserDefaults.standard.string(forKey: key)
        return (v?.isEmpty ?? true) ? nil : v
    }

    private static let all: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "demo", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }()

    static func respond(_ path: String, method: String) -> JSON? {
        let step = min(6, Int(Date().timeIntervalSince(started) / 6))
        let key: String
        if method == "POST" && path.hasSuffix("/share") { return decode(["ok": true, "url": "https://web-production-110a6.up.railway.app/s/demo"]) }
        if method == "POST" { return decode(["ok": true, "id": "demo-run"]) }
        switch path {
        case "/api/app/me": key = "me"
        case "/api/checks": key = "list-\(step)"
        case "/api/check/demo-run": key = "run-\(step)"
        case "/api/check/demo-done": key = "done"
        case "/api/check/demo-old": key = "old"
        case "/api/check/demo-error": key = "error"
        case "/api/check/demo-closed": key = "closed"
        case "/api/check/demo-nothing": key = "nothing"
        case "/api/check/demo-watch": key = "watch"
        default: return nil
        }
        guard let obj = all[key] else { return nil }
        return decode(obj)
    }

    static func frame(_ path: String = "") -> Data? {
        let name = path.hasSuffix("background.jpg") ? "demo-bg" : "demo"
        return Bundle.main.url(forResource: name, withExtension: "jpg").flatMap { try? Data(contentsOf: $0) }
    }

    private static func decode(_ obj: Any) -> JSON? {
        guard var text = (try? JSONSerialization.data(withJSONObject: obj)).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        let iso = ISO8601DateFormatter()
        text = text.replacingOccurrences(of: "__NOW__", with: iso.string(from: Date().addingTimeInterval(-600)))
        text = text.replacingOccurrences(of: "__AGO3__", with: iso.string(from: Date().addingTimeInterval(-3 * 86400)))
        return try? JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }
}
#endif
