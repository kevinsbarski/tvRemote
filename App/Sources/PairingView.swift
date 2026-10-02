import SwiftUI

struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var code = ""
    @FocusState private var focused: Bool

    private var isValid: Bool { code.count == 6 && code.allSatisfy(\.isHexDigit) }

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "tv.badge.wifi").font(.system(size: 52)).foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("Pair with \(model.pairingTarget?.name ?? "TV")").font(.title2.bold())
                Text("Enter the code shown on your TV").foregroundStyle(.secondary)
            }

            ZStack {
                TextField("", text: $code)
                    .focused($focused)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .opacity(0.01)
                    .onChange(of: code) { _, new in
                        code = String(new.uppercased().filter(\.isHexDigit).prefix(6))
                    }
                HStack(spacing: 8) {
                    ForEach(0..<6, id: \.self) { i in
                        let ch = i < code.count ? String(Array(code)[i]) : ""
                        Text(ch)
                            .font(.system(size: 28, weight: .semibold, design: .monospaced))
                            .frame(width: 46, height: 58)
                            .background(.quaternary, in: .rect(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(i == code.count ? Color.accentColor : .clear, lineWidth: 2))
                    }
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { focused = true }

            if let err = model.pairingError {
                Text(err).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal)
            }

            Button {
                model.submitCode(code)
            } label: {
                if model.isPairingBusy { ProgressView() } else { Text("Pair").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!isValid || model.isPairingBusy)
            .padding(.horizontal, 40)

            Button("Cancel", role: .cancel) { model.cancelPairing() }
            Spacer()
        }
        .padding()
        .onAppear { focused = true }
    }
}
