import Foundation

enum Platform {
    static func name(_ code: String) -> String {
        ["TT": "TikTok", "IG": "Instagram", "YT": "YouTube", "X": "X"][code] ?? "Web"
    }
}

enum When {
    private static let iso = ISO8601DateFormatter()
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM d"; return f }()
    private static let clock: DateFormatter = { let f = DateFormatter(); f.timeStyle = .short; return f }()

    static func date(_ s: String) -> Date? { iso.date(from: s) }
    static func short(_ d: Date?) -> String { d.map { day.string(from: $0) } ?? "" }
    static func time(_ d: Date?) -> String { d.map { clock.string(from: $0) } ?? "" }
    static func isToday(_ d: Date?) -> Bool { d.map { Calendar.current.isDateInToday($0) } ?? false }

    static func checked(_ d: Date?) -> String {
        guard let d else { return "" }
        if Calendar.current.isDateInToday(d) { return "checked today" }
        if Calendar.current.isDateInYesterday(d) { return "checked yesterday" }
        return "checked " + day.string(from: d)
    }
}

/// The 0.6.1 verdicts. They compare the video with its origin, not with the truth.
let verdictName: [String: String] = [
    "matches_origin": "Matches origin", "stretched": "Stretched", "missing_context": "Missing context",
    "misattributed": "Misattributed", "outdated": "Outdated", "contradicted": "Contradicted by origin",
    "no_origin_found": "No origin found",
]

let typeLabel: [String: String] = [
    "record_or_filing": "document", "study_or_dataset": "document", "transcript_or_footage": "document",
    "official_statement": "own_words", "own_post": "own_words", "news_or_analysis": "reporting",
    "advocacy": "claim", "social_post": "claim", "reference": "reporting", "other": "claim",
]

let labelName: [String: String] = [
    "document": "A document", "own_words": "In their own words", "reporting": "Reporting", "claim": "A claim", "not_found": "Not found",
]

/// Letters and digits only, lowercased: for spotting the same passage written two ways.
private func squash(_ s: String) -> String {
    String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
}

/// A source's date, short: "Dec 4, 2026" from ISO dates or web-style dates ("Wed, 28 Oct 2026 10:00:00 GMT").
func sourceDate(_ s: String) -> String {
    let t = s.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return "" }
    let out = DateFormatter(); out.dateFormat = "MMM d, yyyy"
    let inp = DateFormatter(); inp.locale = Locale(identifier: "en_US_POSIX")
    for f in ["yyyy-MM-dd", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss zzz", "dd MMM yyyy", "MMMM d, yyyy"] {
        inp.dateFormat = f
        if let d = inp.date(from: f == "yyyy-MM-dd" ? String(t.prefix(10)) : t) { return out.string(from: d) }
    }
    return t.count > 12 ? "" : t
}

private func host(_ url: String) -> String {
    (URL(string: url)?.host ?? url).replacingOccurrences(of: "www.", with: "")
}

private func firstFrame(_ check: JSON) -> String? {
    let frames = check["data"]["frames"].array
    guard !frames.isEmpty else { return nil }
    let name = frames[frames.count / 3]["name"].string
    return name.isEmpty ? nil : name
}

/// A 0.7 claim's stage, as the server names it, on the three-part track.
func stageOf(_ name: String) -> Int? {
    switch name {
    case "claim": return 0
    case "who": return 1
    case "true", "answer": return 2
    case "done", "stopped": return 3
    default: return nil
    }
}

/// One row in the Checks list.
struct CheckSummary: Identifiable, Equatable {
    let id: String
    let platform: String
    let creator: String
    let status: String
    let step: String
    let created: Date?
    let claim: String
    let result: String
    let frame: String?
    let stage: Int
    let look: CheckLook
    /// Each part's result, for "3 PARTS · 1 CONFIRMED, 2 NOT TRUE".
    let parts: [String]
    let noClaim: Bool

    var running: Bool { status == "queued" || status == "running" }
    var failed: Bool { status == "error" }
    /// The picture for the row: the cover, else a frame.
    var thumb: String? { look.cover ?? frame }

    init(_ j: JSON) {
        id = j["id"].string
        look = CheckLook(checkID: j["id"].string, data: j["data"])
        parts = j["central"]["parts"].array.map(\.string)
        noClaim = !j["data"]["no_claim"].string.isEmpty
        platform = j["platform"].string
        creator = j["creator"].string
        status = j["status"].string
        step = j["step"].string
        created = When.date(j["created_at"].string)
        frame = firstFrame(j)
        let c = j["central"]
        let running = status == "queued" || status == "running"
        let claimText = c["claim"].string.isEmpty ? j["title"].string : c["claim"].string
        if !claimText.isEmpty { claim = claimText }
        else if running { claim = "Reading the video" }
        else if status == "error" { claim = "This check didn't finish" }
        else { claim = "No checkable claim in this one" }
        if status == "error" { result = j["error"].string }
        else if j["data"]["pipeline"].string == "0.7" { result = c["headline"].string }
        else { result = verdictName[c["verdict"].string] ?? "" }
        if !running { stage = 3 }
        else if c.isNull { stage = 0 }
        else if let s = stageOf(c["stage"].string) { stage = s }
        else {
            switch c["status"].string {
            case "researching": stage = 2
            case "tracing": stage = 1
            default: stage = 0
            }
        }
    }
}

struct SourceItem: Identifiable, Equatable {
    let id: String
    let ref: String
    let name: String
    let title: String
    let url: String
    let date: String
    let kind: String
    let passage: String
    let tells: String
    let maker: String
    let makerInterest: String

    var kindName: String { labelName[kind] ?? "" }
    /// What the maker stands to gain, when the research found something worth saying.
    var stake: String {
        let t = makerInterest.trimmingCharacters(in: .whitespacesAndNewlines)
        let none = ["", "none", "none clear", "none known", "unclear", "unknown", "n/a", "no clear interest"]
        return none.contains(t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) ? "" : t
    }
    /// The line a list shows: the words themselves when we have them, else the page title.
    var quote: String { passage.isEmpty ? title : "\u{201C}\(passage)\u{201D}" }
}

/// One part of the claim and how it came out.
struct PartResult: Identifiable, Equatable {
    let id: String
    let question: String
    let result: String
    let line: String
}

struct SettleDoc: Identifiable, Equatable {
    let id: String
    let name: String
    let wouldShow: String
    let status: String
    let statusName: String
    let reason: String
    let holder: String
    let howToGet: String
}

/// Everything the check page shows, taken only from what the checker found.
struct CheckDetail: Equatable {
    let id: String
    let url: String
    let platform: String
    let creator: String
    let status: String
    let step: String
    let error: String
    let created: Date?
    let frame: String?
    let claim: String
    let stage: Int
    let has07: Bool
    let who: String
    let headline: String
    let lines: [String]
    let sources: [SourceItem]
    let settle: [SettleDoc]
    let keepAsking: [String]
    let look: CheckLook
    let parts: [PartResult]
    /// Why there was nothing to check (an opinion, a joke), when the checker found no claim.
    let noClaim: String
    /// The parts the plan will check, shown while it runs.
    let planParts: [PartResult]
    /// Where the claim comes from, once the origin is confirmed (shown while "Is it true" runs).
    let originNote: String
    /// The settling documents while the research runs.
    let liveDocs: [SettleDoc]
    let claimStatus: String
    let onScreen: Bool
    /// The checker found a claim in the post (claim falls back to the title when it didn't).
    let foundClaim: Bool

    var running: Bool { status == "queued" || status == "running" }
    var finished: Bool { !running }
    var thumb: String? { look.cover ?? frame }
    /// Nothing came back from the post: no cover, no frames, no words.
    var couldntOpen: Bool { status == "error" && thumb == nil && !foundClaim }
    /// Stopped partway (an error, or a 0.7 check that stopped before its finding).
    var stopped: Bool { status == "error" || (status == "partial" && !has07 && phase == "stopped") }

    init(_ j: JSON) {
        id = j["id"].string
        look = CheckLook(checkID: j["id"].string, data: j["data"])
        noClaim = j["data"]["no_claim"].string
        url = j["url"].string
        platform = j["platform"].string
        creator = j["creator"].string
        status = j["status"].string
        step = j["step"].string
        error = j["error"].string
        created = When.date(j["created_at"].string)
        frame = firstFrame(j)

        let claims = j["claims"].array
        let central = claims.first(where: { $0["central"].bool })
            ?? claims.first(where: { !["opinion", "unchecked"].contains($0["status"].string) })
            ?? .null
        claim = central["claim"].string.isEmpty ? j["title"].string : central["claim"].string
        foundClaim = !central["claim"].string.isEmpty

        let running = status == "queued" || status == "running"
        let v07 = central["data"]["v07"]
        let finding = v07["finding"]
        has07 = !finding.isNull

        // "Planning the research" happens at the claim stage, so a found claim waiting to be traced is still stage 0.
        if !running { stage = 3 }
        else if central.isNull { stage = 0 }
        else if let s = stageOf(central["data"]["stage"].string) { stage = s }
        else { stage = central["status"].string == "researching" ? 2 : (central["status"].string == "tracing" ? 1 : 0) }

        // The trace, as sources. Shown while it runs, and as "How we know" for older checks.
        let chain: [SourceItem] = central["chain"].array.enumerated().map { i, h in
            let kind = h["kind"].string == "unsupported" ? "claim" : (typeLabel[h["source_type"].string] ?? "reporting")
            let name = [h["source_name"].string, h["publisher"].string, host(h["url"].string)].first { !$0.isEmpty } ?? ""
            // The hop's own id, so a hop dropped mid-run doesn't shift the rest (and reprint them).
            let hop = h["id"].string
            return SourceItem(id: hop.isEmpty ? "S\(i + 1)" : "H\(hop)", ref: "S\(i + 1)", name: name, title: h["title"].string, url: h["url"].string,
                              date: sourceDate(h["published_at"].string), kind: kind, passage: h["passage"].string,
                              tells: h["compare"].string, maker: "", makerInterest: "")
        }

        phase = central["data"]["stage"].string
        claimStatus = central["status"].string
        onScreen = central["where_said"].string == "on_screen"
        planParts = v07["plan"]["parts"].array.map { p in
            let pid = p["id"].string
            let settled = v07["parts"].array.first { $0["part_id"].string == pid }
            return PartResult(id: pid, question: p["question"].string.isEmpty ? p["text"].string : p["question"].string,
                              result: settled?["result"].string ?? "", line: settled?["line"].string ?? "")
        }
        originNote = v07["origin"]["knowledge_from"].string
        liveDocs = v07["documents"].array.map { d in
            SettleDoc(id: d["id"].string, name: d["name"].string, wouldShow: d["would_show"].string, status: d["status"].string,
                      statusName: d["status_name"].string, reason: d["reason"].string, holder: d["holder"].string,
                      howToGet: d["how_to_get"].string)
        }

        // Passages the research has recorded so far, printed after the trace while it runs.
        // One document can give several passages; each is its own receipt.
        let gathered: [SourceItem] = v07["evidence"].array.map { e in
            let url = e["url"].string
            let id = e["id"].string.isEmpty ? "E\(e["passage_id"].string)" : e["id"].string
            return SourceItem(id: id, ref: id, name: e["name"].string.isEmpty ? host(url) : e["name"].string,
                              title: e["title"].string, url: url, date: sourceDate(e["date"].string), kind: e["label"].string,
                              passage: e["passage"].string, tells: e["tells"].string, maker: e["maker"].string,
                              makerInterest: e["maker_interest"].string)
        }

        if has07 {
            who = tidyWho(finding["who_said_it"].string)
            let iit = finding["is_it_true"]
            headline = iit["headline"].string
            lines = iit["parts"].array.map { $0["line"].string }.filter { !$0.isEmpty }
            parts = iit["parts"].array.map { p in
                PartResult(id: p["part_id"].string, question: p["question"].string, result: p["result"].string, line: p["line"].string)
            }
            sources = finding["how_we_know"].array.map { h in
                SourceItem(id: h["ref"].string, ref: h["ref"].string, name: h["name"].string, title: h["title"].string,
                           url: h["url"].string, date: sourceDate(h["date"].string), kind: h["label"].string, passage: h["passage"].string,
                           tells: h["tells"].string, maker: h["maker"].string, makerInterest: h["maker_interest"].string)
            }
            settle = finding["what_would_settle_it"].array.map { d in
                SettleDoc(id: d["id"].string, name: d["name"].string, wouldShow: d["would_show"].string, status: d["status"].string,
                          statusName: d["status_name"].string, reason: d["reason"].string, holder: d["holder"].string,
                          howToGet: d["how_to_get"].string)
            }
            keepAsking = finding["keep_asking"].array.map { $0.string }.filter { !$0.isEmpty }
        } else {
            who = central["bottom_line"].string
            headline = verdictName[central["verdict"].string] ?? ""
            lines = []
            parts = []
            sources = chain
            settle = []
            keepAsking = []
        }
        // The same words from the same site only print once, even when one copy has a little more around it
        // ("Latest Action: 12/04 Presented to President" and "12/04 Presented to President").
        var ids = Set<String>()
        var kept: [SourceItem] = []
        for r in chain + gathered where ids.insert(r.id).inserted {
            let words = squash(r.passage)
            let dup = !words.isEmpty && kept.contains { k in
                let other = squash(k.passage)
                return host(k.url) == host(r.url) && !other.isEmpty && (other.contains(words) || words.contains(other))
            }
            if !dup { kept.append(r) }
        }
        receipts = kept
    }

    /// The trace and the research so far, printed in while the check runs.
    let receipts: [SourceItem]
    /// The checker's own stage name: claim, who, true, answer, done.
    let phase: String
}

/// Drops a "First said in public by" sentence that has no name in it (the checker sometimes leaves it blank).
private func tidyWho(_ s: String) -> String {
    guard let r = s.range(of: #"\s*First said in public by[^A-Za-z0-9]*$"#, options: .regularExpression) else { return s }
    return String(s[..<r.lowerBound])
}
