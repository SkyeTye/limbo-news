import SwiftUI
import UIKit

// The keyboard rules every search bar shares: pull the bar down to put the keyboard away, and the keyboard
// never stays up without its bar.

/// Put the keyboard away, whichever field has it.
@MainActor func closeKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

extension View {
    /// While typing, a deliberate pull down on the bar (about 45 points) puts the keyboard away, and the bar rides down with it.
    /// A drag, not a tap, and simultaneous, so the field and the buttons beside it still get their taps.
    func pullDownClosesKeyboard(_ typing: FocusState<Bool>.Binding) -> some View {
        simultaneousGesture(keyboardPull(typing, in: .local))
    }

    /// The same pull for a bar in a sheet. There a pull would drag the sheet instead, so while typing the bar takes it first,
    /// and it's measured against the screen, not the sheet. Not typing, the pull is the sheet's again.
    func pullDownClosesKeyboardInSheet(_ typing: FocusState<Bool>.Binding) -> some View {
        highPriorityGesture(keyboardPull(typing, in: .global), including: typing.wrappedValue ? .all : .subviews)
    }

    private func keyboardPull(_ typing: FocusState<Bool>.Binding, in space: CoordinateSpace) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: space)
            .onChanged { v in
                guard typing.wrappedValue, v.translation.height > 45, v.translation.height > abs(v.translation.width) * 1.5 else { return }
                typing.wrappedValue = false
            }
    }

    /// The keyboard goes away when something opens over the page (or closes again). Otherwise iOS remembers
    /// it was up and brings it back on return, sometimes without the bar.
    func closesKeyboard<V: Equatable>(when value: V) -> some View {
        onChange(of: value) { _, _ in closeKeyboard() }
    }
}
