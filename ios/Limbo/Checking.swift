import SwiftUI

/// The checking screens (Round 3): opening the post, watching it, the claim, who said it, is it true.
/// Each shows only what the checker has found so far. Text sits on cards, never on the bare glow.
struct CheckingScreen: View {
    let check: CheckDetail
    let receipts: [SourceItem]
    let printingID: String?
    let printerLabel: String

    private enum Screen { case opening, watching, claim, who, isTrue }

    private var screen: Screen {
        let c = check
        if c.claim.isEmpty { return c.thumb == nil ? .opening : .watching }
        switch c.stage {
        case 0: return .claim
        case 1: return .who
        default: return .isTrue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch screen {
            case .opening: opening
            case .watching: watching
            case .claim: claimScreen
            case .who: whoScreen
            case .isTrue: trueScreen
            }
        }
        .animation(.easeInOut(duration: 0.4), value: screen)
    }

    // MARK: Opening / watching

    private var opening: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.white.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1))
                Text(Platform.name(check.platform))
                    .font(.archivo(18, wide: true))
                    .foregroundStyle(Wrap.white)
                ScanLine()
            }
            .frame(width: 150, height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            VStack(spacing: 6) {
                Text(check.status == "queued" ? "Waiting to start" : "Opening the post")
                    .font(.archivo(24)).foregroundStyle(Wrap.white)
                Text(check.url).font(.mono(11)).foregroundStyle(Wrap.label).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .wrapCard()
        .padding(.top, 50)
    }

    private var watching: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Spacer()
                ZStack {
                    CoverThumb(checkID: check.id, name: check.thumb, width: 150, height: 210, radius: 18)
                    ScanLine()
                }
                .frame(width: 150, height: 210)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                Spacer()
            }
            Text("Watching the video").font(.archivo(24)).foregroundStyle(Wrap.white)
            let finding = check.step == "Finding the central claim"
            let photos = check.step == "Looking at the photos"
            StepLine(text: photos ? "Looking at the photos" : "Reading the text on screen", state: finding ? .done : .now)
            StepLine(text: "Reading the caption", state: finding ? .done : .next)
            StepLine(text: "Listening for the one thing it says that we can check", state: finding ? .now : .next)
        }
        .wrapCard()
        .padding(.top, 30)
    }

    // MARK: Claim

    private var whereSaid: String {
        check.onScreen ? "Said on screen" : "Said in the video"
    }

    private var claimScreen: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                WrapLabel("The claim · \(whereSaid)")
                Text(check.claim).font(.archivo(23)).foregroundStyle(check.look.accent).fixedSize(horizontal: false, vertical: true)
            }
            .wrapCard()
            VStack(alignment: .leading, spacing: 10) {
                WrapLabel("What we'll check")
                if check.planParts.isEmpty {
                    StepLine(text: check.step.isEmpty ? "Planning the research" : check.step, state: .now)
                } else {
                    FlowChips(items: check.planParts.map(\.question))
                }
            }
            .wrapCard()
        }
    }

    // MARK: Who said it

    private var claimCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(check.claim).font(.geist(15, .medium)).foregroundStyle(Wrap.white).lineSpacing(2)
            Text([handle(check.creator), Platform.name(check.platform)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.geist(12.5)).foregroundStyle(Wrap.label)
            if screen == .isTrue && !check.originNote.isEmpty {
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.vertical, 2)
                Text(check.originNote).font(.geist(13.5)).foregroundStyle(Wrap.body).lineSpacing(2)
            }
        }
        .wrapCard(16)
    }

    private var whoScreen: some View {
        VStack(alignment: .leading, spacing: 14) {
            claimCard
            Text("Where did this story come from?")
                .font(.archivo(24)).foregroundStyle(Wrap.white)
                .padding(.horizontal, 2).padding(.top, 6)
                .shadow(color: .black.opacity(0.6), radius: 8)
            VStack(alignment: .leading, spacing: 0) {
                StepLine(text: [handle(check.creator), Platform.name(check.platform)].filter { !$0.isEmpty }.joined(separator: " · "),
                         detail: "Where you saw it", state: .done)
                StepLine(text: check.step.isEmpty ? "Tracing who said it" : check.step, state: .now)
                StepLine(text: "Next: is this where it starts?", state: .next)
            }
            .wrapCard(16)
            printer
        }
    }

    // MARK: Is it true

    private var trueScreen: some View {
        VStack(alignment: .leading, spacing: 14) {
            claimCard
            Text(check.phase == "answer" ? "Writing the answer" : "Does each part hold up?")
                .font(.archivo(24)).foregroundStyle(Wrap.white)
                .padding(.horizontal, 2).padding(.top, 6)
                .shadow(color: .black.opacity(0.6), radius: 8)
            if !check.planParts.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(check.planParts) { p in
                        if p.result.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.bottom, 8)
                                HStack(alignment: .firstTextBaseline) {
                                    Text(p.question).font(.geist(15, .semibold)).foregroundStyle(Wrap.white)
                                    Spacer(minLength: 8)
                                    PulseDot()
                                }
                            }
                            .padding(.bottom, 12)
                        } else {
                            PartRow(part: p)
                        }
                    }
                }
                .wrapCard()
            }
            let docs = check.liveDocs.filter { !$0.name.isEmpty }
            if !docs.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    WrapLabel("What would settle it").padding(.bottom, 4)
                    ForEach(docs) { d in SettleRow(doc: d) }
                }
                .wrapCard()
            }
            printer
        }
    }

    // MARK: The trail of sources, printed in

    private var printer: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                ForEach(receipts) { r in
                    Receipt(source: r, tornOff: r.id != printingID)
                        .modifier(PrintIn(active: r.id == printingID))
                }
            }
            .padding(.horizontal, 12)
            .zIndex(1)
            let printingNow = printingID != nil
            Printer(label: printerLabel)
                .padding(.horizontal, -4)
                .padding(.top, receipts.isEmpty ? 0 : (printingNow ? -19 : 12))
                .animation(.easeOut(duration: 0.35), value: printingNow)
                .id("printer")
        }
        .padding(.top, 2)
    }
}

/// A step in a checking screen: done (check), now (pulsing), or next (dim).
struct StepLine: View {
    enum Phase { case done, now, next }
    let text: String
    var detail = ""
    let state: Phase

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(hex: 0xA6F0B4))
                case .now: PulseDot()
                case .next: Circle().strokeBorder(Wrap.off, lineWidth: 1.5).frame(width: 9, height: 9)
                }
            }
            .frame(width: 16, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                if !detail.isEmpty { Text(detail.uppercased()).font(.mono(10.5, .medium)).tracking(1).foregroundStyle(Wrap.label) }
                Text(text)
                    .font(.geist(15, state == .now ? .medium : .regular))
                    .foregroundStyle(state == .next ? Wrap.off : Wrap.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

struct PulseDot: View {
    var color: Color = Wrap.purple
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color, radius: 4)
            .opacity(on ? 1 : 0.35)
            .onAppear {
                guard !reduceMotion else { on = true; return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

/// A light line sweeping down over a picture while it's being read.
struct ScanLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var down = false

    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, Wrap.purple.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
                .offset(y: down ? g.size.height : -40)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: false)) { down = true }
        }
    }
}

/// Part chips that wrap onto new lines.
struct FlowChips: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { q in
                Text(q)
                    .font(.geist(14, .medium))
                    .foregroundStyle(Wrap.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The stage bar pinned at the bottom while a check runs.
struct StageBar: View {
    let stage: Int

    var body: some View {
        WrapTrack(stage: stage, labels: true)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)
            .background {
                LinearGradient(stops: [.init(color: Wrap.ink.opacity(0), location: 0),
                                       .init(color: Wrap.ink.opacity(0.92), location: 0.4),
                                       .init(color: Wrap.ink.opacity(0.96), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
    }
}
