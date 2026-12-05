import SwiftUI

struct CheckSheetView: View {
    let which: CheckSheet
    let check: CheckDetail
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch which {
                    case .doIt: steps
                    case .know: sources
                    case .settle: SettleList(docs: check.settle)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { ref in
                if let s = check.sources.first(where: { $0.id == ref }) { SourceDetail(source: s) }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Ink.card)
        .presentationDragIndicator(.visible)
        #if DEBUG
        .onAppear { if let ref = Demo.arg("demoSource") { path = [ref] } }
        #endif
    }

    private var title: String {
        switch which {
        case .doIt: return "What you can do"
        case .know: return "How we know"
        case .settle: return "What would settle it"
        }
    }

    private var steps: some View {
        ForEach(Array(check.canDo.enumerated()), id: \.offset) { i, text in
            HStack(alignment: .top, spacing: 12) {
                Text("\(i + 1)")
                    .font(.mono(13, .medium))
                    .foregroundStyle(Ink.page)
                    .frame(width: 24, height: 24)
                    .background(Ink.lilac)
                    .clipShape(Circle())
                Text(text).font(.geist(15.5)).foregroundStyle(Ink.text).lineSpacing(2)
                Spacer(minLength: 0)
            }
            .padding(16)
            .glass(18)
        }
    }

    private var sources: some View {
        ForEach(check.sources) { s in
            NavigationLink(value: s.id) {
                HStack(alignment: .top, spacing: 12) {
                    Circle().fill(Ink.label(s.kind)).frame(width: 8, height: 8).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 4) {
                        Text([s.name, s.kindName].filter { !$0.isEmpty }.joined(separator: " · ").uppercased())
                            .font(.mono(10.5))
                            .tracking(0.8)
                            .foregroundStyle(Ink.muted)
                            .lineLimit(1)
                        Text(s.quote)
                            .font(.geist(15))
                            .foregroundStyle(Ink.text)
                            .multilineTextAlignment(.leading)
                            .lineSpacing(1.5)
                            .lineLimit(4)
                        if !s.passage.isEmpty && !s.title.isEmpty {
                            Text(s.title)
                                .font(.geist(12.5))
                                .foregroundStyle(Ink.muted)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.muted).padding(.top, 4)
                }
                .padding(14)
                .glass(18)
            }
            .buttonStyle(.plain)
        }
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
        .navigationTitle(source.ref)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The documents that would settle it. One open at a time; the reason shows only when open.
struct SettleList: View {
    let docs: [SettleDoc]
    @State private var open: String?

    var body: some View {
        ForEach(docs) { d in
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { open = open == d.id ? nil : d.id }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        Text(d.name).font(.geist(16, .semibold)).foregroundStyle(Ink.text).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Text(d.statusName.uppercased())
                            .font(.mono(10))
                            .tracking(0.6)
                            .foregroundStyle(tone(d.status))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .overlay(Capsule().strokeBorder(tone(d.status).opacity(0.6), lineWidth: 1))
                    }
                    if !d.wouldShow.isEmpty {
                        Text(d.wouldShow).font(.geist(14)).foregroundStyle(Ink.soft).multilineTextAlignment(.leading)
                    }
                    if open == d.id {
                        VStack(alignment: .leading, spacing: 6) {
                            if !d.reason.isEmpty { Text(d.reason).font(.geist(14)).foregroundStyle(Ink.text) }
                            if !d.holder.isEmpty { Text("Held by \(d.holder)").font(.geist(13)).foregroundStyle(Ink.muted) }
                            if !d.howToGet.isEmpty { Text(d.howToGet).font(.geist(13)).foregroundStyle(Ink.muted) }
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.top, 2)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glass(18)
            }
            .buttonStyle(.plain)
        }
    }

    private func tone(_ status: String) -> Color {
        switch status {
        case "found": return Ink.mint
        case "out_of_reach": return Ink.amber
        case "doesnt_exist": return Ink.rose
        default: return Ink.muted
        }
    }
}
