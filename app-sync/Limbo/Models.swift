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
    /// What the check is about in a few words (checker's finding.title); older checks have none.
    let title: String
    /// The topic folder this check files into (set by the checker; older checks get a keyword guess).
    let topic: String
    /// The trick the check named ("Number changed"), and questions still worth asking. For Home.
    let trick: String
    let keepAsking: [String]

    var running: Bool { status == "queued" || status == "running" }
    var failed: Bool { status == "error" }
    /// The picture for the row: the cover, else a frame, else the check's own glow. Every row has one.
    var thumb: String? { look.cover ?? frame ?? look.background }

    init(_ j: JSON) {
        id = j["id"].string
        look = CheckLook(checkID: j["id"].string, data: j["data"])
        parts = j["central"]["parts"].array.map(\.string)
        noClaim = !j["data"]["no_claim"].string.isEmpty
        topic = j["topic"].string.isEmpty ? "Other" : j["topic"].string
        title = j["central"]["title"].string
        trick = j["central"]["trick"].string
        keepAsking = j["central"]["keep_asking"].array.map(\.string).filter { !$0.isEmpty }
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
        else if ["0.7", "quick"].contains(j["data"]["pipeline"].string) { result = c["headline"].string }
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
    /// The saved page this came from (opens in the reader), the parts it backs, and the settling document it is.
    var sourceID = ""
    var partIDs: [String] = []
    var docID = ""
    /// Where the words sit in the saved page (-1: find them by their text).
    var location = -1
    /// What the source is, in a few words ("News story about the MIT study"). Checks before SOP 0.7.9 have none.
    var what = ""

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
    /// The parts this document would settle, so the live view can put it under its part.
    var partIDs: [String] = []
}

/// A page the research is opening right now (server: data.looking), for the live view.
struct Looked: Identifiable, Equatable {
    var id: String { url }
    let site: String
    let url: String
    let phase: String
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
    /// Pages the research has opened, in order, as it opens them.
    let looking: [Looked]
    /// Where it started, in one line: own reporting, or repeated from whom. Older checks: the first sentence of the origin note.
    let started: String
    /// The settling documents while the research runs.
    let liveDocs: [SettleDoc]
    let claimStatus: String
    let onScreen: Bool
    /// The checker found a claim in the post (claim falls back to the title when it didn't).
    let foundClaim: Bool
    /// The trick behind the claim, like "Number changed" (SOP 0.8). Empty when none was named.
    let trick: String
    /// "quick" (the one-minute check) or "deep" (Dig deeper, or the full 0.7 research).
    let lane: String
    /// It stopped after its research was saved (usually the cost cap): Finish writes the answer for a few cents.
    let finishable: Bool
    /// What the check is about in a few words (finding.title), for following the story. Falls back to the claim.
    let subject: String
    /// The broad topic folder ("Politics"), or "Other".
    let topic: String
    var canDigDeeper: Bool { finished && has07 && lane == "quick" }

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
        finishable = j["finishable"].bool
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
        let ft = finding["title"].string
        subject = !ft.isEmpty ? ft : (claim.count <= 60 ? claim : String(claim.prefix(57)) + "\u{2026}")
        topic = finding["topic"].string.isEmpty ? (j["topic"].string.isEmpty ? "Other" : j["topic"].string) : finding["topic"].string
        let tt = finding["trick"]["type"].string
        trick = (tt.isEmpty || tt == "other") ? "" : finding["trick"]["name"].string
        lane = finding["lane"].string.isEmpty ? (j["data"]["lane"].string.isEmpty ? "deep" : j["data"]["lane"].string) : finding["lane"].string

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
        let line = v07["finding"]["started"].string
        if !line.isEmpty { started = line }
        else {
            let note = v07["origin"]["knowledge_from"].string
            var first = ""
            note.enumerateSubstrings(in: note.startIndex..., options: .bySentences) { sub, _, _, stop in
                first = (sub ?? "").trimmingCharacters(in: .whitespacesAndNewlines); stop = true
            }
            started = first
        }
        liveDocs = v07["documents"].array.map { d in
            SettleDoc(id: d["id"].string, name: d["name"].string, wouldShow: d["would_show"].string, status: d["status"].string,
                      statusName: d["status_name"].string, reason: d["reason"].string, holder: d["holder"].string,
                      howToGet: d["how_to_get"].string, partIDs: d["part_ids"].array.map(\.string))
        }
        looking = j["data"]["looking"].array.map { Looked(site: $0["site"].string, url: $0["url"].string, phase: $0["phase"].string) }

        // Passages the research has recorded so far, printed after the trace while it runs.
        // One document can give several passages; each is its own receipt.
        let gathered: [SourceItem] = v07["evidence"].array.filter { !looksLikeCode($0["passage"].string) }.map { e in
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
            // Which parts each passage backs comes from the research's own record (v07.evidence).
            var partsOf: [String: [String]] = [:]
            for e in v07["evidence"].array { partsOf[e["id"].string] = e["part_ids"].array.map(\.string) }
            sources = finding["how_we_know"].array.map { h in
                var s = SourceItem(id: h["ref"].string, ref: h["ref"].string, name: h["name"].string, title: h["title"].string,
                                   url: h["url"].string, date: sourceDate(h["date"].string), kind: h["label"].string, passage: h["passage"].string,
                                   tells: h["tells"].string, maker: h["maker"].string, makerInterest: h["maker_interest"].string)
                s.sourceID = h["source_id"].string
                s.partIDs = h["part_ids"].array.isEmpty ? (partsOf[h["ref"].string] ?? []) : h["part_ids"].array.map(\.string)
                s.docID = h["doc_id"].string
                s.what = h["what"].string
                return s
            }
            settle = finding["what_would_settle_it"].array.map { d in
                SettleDoc(id: d["id"].string, name: d["name"].string, wouldShow: d["would_show"].string, status: d["status"].string,
                          statusName: d["status_name"].string, reason: d["reason"].string, holder: d["holder"].string,
                          howToGet: d["how_to_get"].string, partIDs: d["part_ids"].array.map(\.string))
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


/// Search syntax, JSON or markup: never shown as evidence (the checker rejects these too).
func looksLikeCode(_ s: String) -> Bool {
    if s.range(of: #"[{\[]\s*"\w+"\s*:|"\s*:\s*[{\[]|</?[a-z][\w-]*(\s[^>]*)?>"#, options: .regularExpression) != nil { return true }
    guard !s.isEmpty else { return false }
    let sym = s.filter { "{}[]<>=;\"\\|".contains($0) }.count
    return Double(sym) / Double(s.count) > 0.06
}

/// The top line while a check runs: short lines that change every few seconds, so there's always news.
enum NowWords {
    static let steps: [String: [String]] = [
        "Starting": ["Getting the check ready"],
        "Fetching the post": ["Opening the post", "Finding the video file", "Checking who posted it"],
        "Downloading the video": ["Downloading the video", "Saving it so we can watch"],
        "Watching the video": ["Watching the video", "Taking stills as it plays", "Noting what's on screen"],
        "Looking at the photos": ["Looking at each photo", "Noting what's on screen"],
        "Transcribing the audio": ["Listening to the audio", "Writing down what's said"],
        "Reading the text on screen": ["Reading the words on screen", "Matching words to moments"],
        "Finding the claim": ["Picking out the main claim", "Finding the fact it rests on", "Checking the exact words"],
        "Finding the central claim": ["Picking out the main claim", "Finding the fact it rests on"],
        "Planning the research": ["Planning the research", "Splitting the claim into parts", "Listing what would settle it"],
        "Tracing who said it": ["Following the story back", "Looking for who said it first", "Comparing how it was told"],
        "Tracing the claim to where it started": ["Following the story back", "Looking for who said it first"],
        "Confirming where it started": ["Checking the starting point", "Making sure it's the real origin"],
        "Gathering the documents": ["Looking for the records", "Searching official sources", "Reading what we found"],
        "Settling each part": ["Weighing each part", "Comparing claim and records"],
        "Writing the answer": ["Writing up what we found", "Keeping it plain"],
        "Final checks": ["Double-checking the answer", "Checking every quote"],
        "Stopping": ["Stopping the check"],
    ]
    static let reads: Set<String> = ["Tracing who said it", "Tracing the claim to where it started", "Confirming where it started",
                                     "Gathering the documents", "Settling each part"]

    /// Every line for this step, the page being read first.
    static func lines(_ step: String, reading: Looked? = nil) -> [String] {
        let s = step.trimmingCharacters(in: .whitespaces)
        var out = s.isEmpty ? ["Getting started"] : (steps[s] ?? [s])
        if let r = reading, !r.site.isEmpty, reads.contains(s) { out.insert("Reading \(r.site)", at: 0) }
        return out
    }

    static func say(_ step: String) -> String { lines(step)[0] }
}

extension SourceItem {
    /// Everything a search of the sources looks through.
    var searchText: String { [name, title, passage, tells, maker].joined(separator: " ") }
}

/// Search that doesn't need exact words: case and accents don't matter, word endings are trimmed
/// ("tracking" finds "tracked"), the start of a word is enough ("vacc" finds "vaccine"), and a small typo
/// still matches ("vacine"). Every word you type has to match something; better matches rank higher.
enum Search {
    private static let skip: Set<String> = ["the", "a", "an", "of", "to", "in", "on", "is", "are", "and", "or", "for", "it", "that",
                                            "this", "about", "with", "was", "be", "by", "at", "as", "from"]

    static func tokens(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map { stem(String($0)) }
    }

    /// A light trim of English endings, so forms of one word meet.
    static func stem(_ w: String) -> String {
        guard w.count > 4 else { return w }
        for end in ["ing", "ies", "ed", "es", "ly", "s"] where w.hasSuffix(end) {
            if end == "s" && w.hasSuffix("ss") { return w }
            let cut = String(w.dropLast(end.count))
            if cut.count >= 3 { return end == "ies" ? cut + "y" : cut }
        }
        return w
    }

    /// How well one typed word matches one word of the text, 0 to 1.
    private static func match(_ q: String, _ t: String) -> Double {
        if q == t { return 1 }
        if q.count >= 2 && t.hasPrefix(q) { return 0.8 }
        if t.count >= 5 && q.count - t.count <= 2 && q.hasPrefix(t) { return 0.6 }
        let limit = q.count >= 7 ? 2 : 1
        if q.count >= 4 && abs(q.count - t.count) <= limit {
            let d = distance(q, t, limit: limit)
            if d == 1 { return 0.6 }
            if d == 2 && limit == 2 { return 0.45 }
        }
        return 0
    }

    /// Edit distance, giving up past the limit.
    private static func distance(_ a: String, _ b: String, limit: Int) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            var best = cur[0]
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                best = min(best, cur[j])
            }
            if best > limit { return limit + 1 }
            prev = cur
        }
        return prev[b.count]
    }

    /// Fields with weights (a title counts more than a platform name). 0 means no match.
    static func score(_ fields: [(String, Double)], _ query: String) -> Double {
        var words = tokens(query)
        let kept = words.filter { !skip.contains($0) }
        if !kept.isEmpty { words = kept }
        guard !words.isEmpty else { return 0 }
        let texts = fields.map { (Set(tokens($0.0)), $0.1) }
        var total = 0.0
        for q in words {
            var best = 0.0
            for (set, weight) in texts {
                for t in set { best = max(best, match(q, t) * weight) }
            }
            if best == 0 { return 0 }
            total += best
        }
        return total
    }

    static func score(_ text: String, _ query: String) -> Double { score([(text, 1)], query) }

    /// The words of a search, as the matcher sees them.
    static func queryWords(_ query: String) -> [String] {
        let words = tokens(query)
        let kept = words.filter { !skip.contains($0) }
        return kept.isEmpty ? words : kept
    }

    /// One word of the text matches one of the search's words.
    static func matches(_ word: String, _ queryWords: [String]) -> Bool {
        guard let t = tokens(word).first else { return false }
        return queryWords.contains { match($0, t) > 0 }
    }
}

struct DocCheck: Hashable { let id: String; let title: String }

/// One document the checks used, across every check (the Documents page).
struct DocumentItem: Identifiable, Equatable {
    let id: String
    let sourceID: String
    let url: String
    let name: String
    let title: String
    let label: String
    let what: String
    let date: String
    let checks: [DocCheck]
    let passages: [SourceItem]

    init(_ j: JSON) {
        sourceID = j["source_id"].string
        url = j["url"].string
        id = sourceID.isEmpty ? url : sourceID
        name = j["name"].string.isEmpty ? host(j["url"].string) : j["name"].string
        title = j["title"].string
        label = j["label"].string
        what = j["what"].string
        date = sourceDate(j["date"].string)
        checks = j["checks"].array.map { DocCheck(id: $0["id"].string, title: $0["title"].string) }
        let (sid, u, n, t, l, d) = (sourceID, url, name, title, label, date)
        passages = j["passages"].array.enumerated().map { i, p in
            var s = SourceItem(id: "\(sid)-\(i)", ref: p["ref"].string, name: n, title: t, url: u, date: d, kind: l,
                               passage: p["passage"].string, tells: p["tells"].string, maker: p["maker"].string, makerInterest: "")
            s.sourceID = sid
            return s
        }
    }

    var kindName: String { labelName[label] ?? "" }
}
