import SwiftUI

/// Samsung and LG pairing: the TV asks its user to allow this phone.
struct ApprovalView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "checkmark.shield").font(.system(size: 52)).foregroundStyle(.tint)
            VStack(spacing: 8) {
                Text("Allow on your TV").font(.title2.bold())
                Text("\(model.approvalTarget?.name ?? "The TV") is showing a request to connect this phone. Use the TV's remote to choose Allow.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            if let err = model.pairingError {
                Text(err).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal)
                Button("Try Again") { model.retryApproval() }
                    .buttonStyle(.borderedProminent)
            } else {
                ProgressView("Waiting for the TV…")
            }
            Button("Cancel", role: .cancel) { model.cancelApproval() }
            Spacer()
        }
        .padding()
    }
}
