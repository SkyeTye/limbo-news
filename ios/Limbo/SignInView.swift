import SwiftUI
import UIKit

struct SignInView: View {
    @EnvironmentObject private var session: Session
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Ink.page.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                Spacer()
                LimboMark(size: 44)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Limbo")
                        .font(.geist(34, .bold))
                        .tracking(-0.6)
                        .foregroundStyle(Ink.text)
                    Text("Limbo is invite only for now. Enter the code you were sent.")
                        .font(.geist(16))
                        .foregroundStyle(Ink.muted)
                }
                TextField("", text: $code, prompt: Text("ABCD-EFGH").foregroundColor(Ink.muted.opacity(0.6)))
                    .font(.mono(22, .medium))
                    .tracking(2)
                    .foregroundStyle(Ink.text)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focused)
                    .onSubmit { Task { await signIn() } }
                    .padding(.horizontal, 18)
                    .frame(height: 58)
                    .glass(18)
                if let error {
                    Text(error)
                        .font(.geist(14))
                        .foregroundStyle(Ink.rose)
                }
                Spacer()
                Button {
                    Task { await signIn() }
                } label: {
                    Text(busy ? "Signing in" : "Sign in")
                        .font(.geist(17, .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(code.isEmpty || busy ? Ink.gray : Ink.text)
                        .foregroundStyle(code.isEmpty || busy ? Ink.muted : Ink.page)
                        .clipShape(Capsule())
                }
                .disabled(code.isEmpty || busy)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 16)
        }
        .onAppear { focused = true }
    }

    private func signIn() async {
        guard !code.isEmpty, !busy else { return }
        busy = true
        error = nil
        do {
            _ = try await LimboAPI.redeem(code: code, device: UIDevice.current.name)
            session.signedIn = true
            await session.refresh()
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}
