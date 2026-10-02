import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.pairingTarget != nil {
                PairingView()
            } else if model.approvalTarget != nil {
                ApprovalView()
            } else if model.pairedTV != nil && !model.isAddingTV {
                RemoteView()
            } else {
                DeviceDiscoveryView()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.selectedID)
    }
}
