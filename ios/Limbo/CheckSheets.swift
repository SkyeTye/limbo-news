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
