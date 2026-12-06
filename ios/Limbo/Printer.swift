import SwiftUI
import UIKit

/// A source printed like a receipt while the check runs.
struct Receipt: View {
    let source: SourceItem
    /// While it prints, the bottom edge is still in the printer: square, no shadow.
    var tornOff = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(source.name.uppercased()).lineLimit(1)
                Spacer()
                Text(source.date)
            }
            .font(.mono(10))
            .tracking(0.6)
            .foregroundStyle(Color(hex: 0x4A4A52))
            Text(source.quote)
                .font(.geist(14))
                .foregroundStyle(Ink.paperInk)
                .lineSpacing(1.5)
                .lineLimit(4)
            HStack(spacing: 8) {
                if !source.kindName.isEmpty {
                    Text(source.kindName.uppercased())
                        .font(.mono(9.5))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Ink.label(source.kind))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                if !source.passage.isEmpty && !source.title.isEmpty {
                    Text(source.title)
                        .font(.geist(11.5))
                        .foregroundStyle(Color(hex: 0x6A6A72))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.white, Ink.paper], startPoint: .top, endPoint: .bottom))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: tornOff ? 6 : 0,
                                          bottomTrailingRadius: tornOff ? 6 : 0, topTrailingRadius: 6))
        .shadow(color: .black.opacity(tornOff ? 0.35 : 0), radius: 5, y: 2)
    }
}

/// Feeds a receipt out of the printer: it grows from its top edge down, like paper coming out of a slot.
struct PrintIn: ViewModifier {
    static let duration: TimeInterval = 2.6
    let active: Bool
    @State private var progress: CGFloat
    @State private var height: CGFloat = 0

    /// A receipt that prints starts closed, so it never shows whole for a frame before printing.
    init(active: Bool) {
        self.active = active
        _progress = State(initialValue: active ? 0 : 1)
    }

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { g in
                Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h }
            })
            .frame(height: height > 0 ? height * progress : (progress < 1 ? 0 : nil), alignment: .top)
            .clipped()
            .onAppear {
                guard active else { return }
                progress = 0
                withAnimation(.linear(duration: PrintIn.duration)) { progress = 1 }
            }
    }
}

/// The printer the receipts come out of while a check runs.
struct Printer: View {
    let label: String
    @State private var blink = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Circle()
                .fill(Ink.lilac)
                .frame(width: 7, height: 7)
                .shadow(color: Ink.lilac, radius: 4)
                .opacity(blink ? 0.35 : 1)
                .padding(.bottom, 3)
            Text(label.uppercased())
                .font(.mono(11))
                .tracking(0.9)
                .foregroundStyle(Ink.dim)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: label)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(height: 54, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            // the slot
            Capsule()
                .fill(Color(hex: 0x050507))
                .overlay(Capsule().strokeBorder(.black.opacity(0.9), lineWidth: 1))
                .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.14)).frame(height: 1).offset(y: 1) }
                .frame(height: 5)
                .padding(.horizontal, 12)
                .padding(.top, 5)
        }
        .glass(18)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { blink = true }
        }
    }
}

/// Scrolling the page yourself stops it from jumping to each new receipt.
struct StopsFollowing: ViewModifier {
    @Binding var following: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { following = false }
            }
        } else {
            content
        }
    }
}

/// Follow-up questions, kept on this phone per check until the server can answer them.
enum FollowUps {
    static func load(_ id: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: "followups.\(id)") ?? []
    }

    static func save(_ id: String, _ qs: [String]) {
        UserDefaults.standard.set(qs, forKey: "followups.\(id)")
    }
}
