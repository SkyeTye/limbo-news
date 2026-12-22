import SwiftUI

/// A source opened from the Evidence side, in a sheet.
struct SourceSheet: View {
    let source: SourceItem

    var body: some View {
        NavigationStack { SourceDetail(source: source) }
            .presentationDetents([.medium, .large])
            .presentationBackground(Ink.card)
            .presentationDragIndicator(.visible)
    }
}

/// One source: what it says, word for word, and a link to read it yourself.
struct SourceDetail: View {
    let source: SourceItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    if !source.kindName.isEmpty {
                        Text(source.kindName.uppercased())
                            .font(.mono(10))
                            .tracking(0.6)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Ink.label(source.kind))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    if !source.date.isEmpty { MonoLabel(source.date) }
                }
                Text(source.name).font(.geist(22, .semibold)).foregroundStyle(Ink.text)
                if !source.title.isEmpty {
                    Text(source.title).font(.geist(15)).foregroundStyle(Ink.soft)
                }
                if !source.passage.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        MonoLabel("What it says", color: Color(hex: 0x4A4A52))
                        Text("\u{201C}\(source.passage)\u{201D}")
                            .font(.geist(15))
                            .foregroundStyle(Ink.paperInk)
                            .lineSpacing(2)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.white, Ink.paper], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if !source.tells.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        MonoLabel("What it tells us")
                        Text(source.tells).font(.geist(15)).foregroundStyle(Ink.text).lineSpacing(2)
                    }
                }
                if !source.maker.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        MonoLabel("Who made it")
                        Text(source.maker)
                            .font(.geist(15))
                            .foregroundStyle(Ink.text)
                        if !source.stake.isEmpty {
                            Text("What they could gain: \(source.stake)")
                                .font(.geist(14))
                                .foregroundStyle(Ink.soft)
                        }
                    }
                }
                if let url = URL(string: source.url), !source.url.isEmpty {
                    Link(destination: url) {
                        HStack {
                            Text("Read it yourself").font(.geist(16, .semibold))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                        }
                        .foregroundStyle(Ink.page)
                        .padding(.horizontal, 18)
                        .frame(height: 50)
                        .background(Ink.text)
                        .clipShape(Capsule())
                    }
                    Text(url.host ?? source.url).font(.mono(11)).foregroundStyle(Ink.muted)
                }
            }
            .padding(16)
        }
        .navigationTitle("Source")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Where it started", opened from the Evidence side: the line that says where it started, a few words of
/// context about that source, and the way to go read it.
struct StartedSheet: View {
    let check: CheckDetail
    var openPost: () -> Void

    private var origin: SourceItem? { check.sources.filter { $0.ref.hasPrefix("S") }.last }
    private var headline: String { check.started.isEmpty ? check.who : check.started }
    /// The fuller story when the headline is the short line; else what the source itself tells us.
    private var context: String {
        if !check.started.isEmpty && !check.who.isEmpty && check.who != check.started { return check.who }
        return origin?.tells ?? ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MonoLabel("Where it started")
                Text(headline).font(.geist(21, .semibold)).foregroundStyle(Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
                if !context.isEmpty {
                    Text(context).font(.geist(15.5)).foregroundStyle(Ink.soft).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let o = origin, let url = URL(string: o.url), !o.url.isEmpty {
                    Link(destination: url) { goButton("Go to where it started") }
                        .padding(.top, 6)
                    Text(url.host ?? o.url).font(.mono(11)).foregroundStyle(Ink.muted)
                } else if !check.url.isEmpty {
                    Button(action: openPost) { goButton("Open the post") }.padding(.top, 6)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .presentationDetents([.medium])
        .presentationBackground(Ink.card)
        .presentationDragIndicator(.visible)
    }

    private func goButton(_ title: String) -> some View {
        HStack {
            Text(title).font(.geist(16, .semibold))
            Spacer()
            Image(systemName: "arrow.up.right")
        }
        .foregroundStyle(Ink.page)
        .padding(.horizontal, 18)
        .frame(height: 50)
        .background(Ink.text)
        .clipShape(Capsule())
    }
}
