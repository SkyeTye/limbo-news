import SwiftUI

/// A follow-up question on a finished check, as the server keeps it. It's answered from the check first;
/// "Look into it" runs a short research round when the check didn't cover it.
struct FollowUp: Identifiable, Equatable {
    var id: String
    var question: String
    var status: String
    var answered: Bool
    var answer: String
    var cites: [SourceItem]
    var found: [SourceItem]
    var researchHint: String
    var error: String
    var progress: String

    var pending: Bool { status == "answering" || status == "researching" }
    /// The check didn't answer it, and a research round could.
    var canResearch: Bool { status == "answered" && !answered && !researchHint.isEmpty }

    init(_ j: JSON) {
        id = j["id"].string
        question = j["question"].string
        status = j["status"].string
        answered = j["answered"].bool
        answer = j["answer"].string
        researchHint = j["research_hint"].string
        error = j["error"].string
        progress = j["progress"].string
        cites = j["cites"].array.map { c in
            var s = SourceItem(id: c["ref"].string, ref: c["ref"].string, name: c["name"].string, title: "", url: c["url"].string,
                               date: "", kind: "", passage: c["passage"].string, tells: "", maker: "", makerInterest: "")
            s.sourceID = c["source_id"].string
            s.location = c["location"].isNull ? -1 : c["location"].int
            return s
        }
        found = j["evidence"].array.map { e in
            var s = SourceItem(id: "Q" + e["id"].string, ref: e["id"].string, name: e["name"].string, title: e["title"].string,
                               url: e["url"].string, date: e["date"].string, kind: e["label"].string, passage: e["passage"].string,
                               tells: e["tells"].string, maker: e["maker"].string, makerInterest: "")
            s.sourceID = e["source_id"].string
            s.location = e["location"].isNull ? -1 : e["location"].int
            return s
        }
    }

    /// A question on its way to the server, shown at once.
    init(asking q: String) {
        id = "local-" + q
        question = q
        status = "answering"
        answered = false
        answer = ""
        cites = []
        found = []
        researchHint = ""
        error = ""
        progress = ""
    }
}

/// One follow-up on the Verdict side: the question, the answer with its sources, and "Look into it" when the
/// check didn't cover it.
struct FollowUpCard: View {
    let item: FollowUp
    let accent: Color
    var openSource: (SourceItem) -> Void
    var research: () -> Void
    var retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapLabel("You asked")
            Text(item.question).font(.geist(16, .medium)).foregroundStyle(Wrap.white).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            switch item.status {
            case "answering":
                working("Looking through this check")
            case "researching":
                if !item.answer.isEmpty { answerText }
                working(item.progress.isEmpty ? "Looking into it" : item.progress)
                Text("This takes about a minute. You can leave and come back.")
                    .font(.geist(12.5)).foregroundStyle(Wrap.label)
            case "error":
                if !item.answer.isEmpty { answerText }
                Text(item.error.isEmpty ? "Something went wrong." : item.error)
                    .font(.geist(13.5)).foregroundStyle(Color(hex: 0xFFAAA5))
                Button("Try again", action: retry).font(.geist(14, .semibold)).foregroundStyle(Wrap.white)
            default:
                answerText
                if !item.cites.isEmpty { citeRow }
                if item.canResearch {
                    Button(action: research) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .bold))
                            Text("Look into it").font(.geist(14, .semibold))
                        }
                        .foregroundStyle(Wrap.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Wrap.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                    Text("Searches a few more pages for this question. About a minute.")
                        .font(.geist(12.5)).foregroundStyle(Wrap.label)
                }
                if item.status == "done" && !item.found.isEmpty {
                    Text(item.found.count == 1 ? "Found 1 new source for this. It's in Evidence." : "Found \(item.found.count) new sources for this. They're in Evidence.")
                        .font(.geist(12.5)).foregroundStyle(Wrap.label)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wrapCard(16)
    }

    private var answerText: some View {
        Text(item.answer).font(.geist(15)).foregroundStyle(Wrap.body).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var citeRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(item.cites) { c in
                    Button { openSource(c) } label: {
                        HStack(spacing: 4) {
                            Text(c.name.isEmpty ? c.ref : c.name).font(.geist(12.5, .semibold)).lineLimit(1)
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(Wrap.white)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Wrap.toggle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 8) {
            PulseDot()
            Text(text).font(.geist(14)).foregroundStyle(Wrap.meta).lineLimit(1)
        }
    }
}
