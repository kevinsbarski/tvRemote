import SwiftUI
import TVRemoteKit

struct DeviceDiscoveryView: View {
    @Environment(AppModel.self) private var model
    @State private var showManual = false
    @State private var manualIP = ""

    private var unpairedDiscovered: [DiscoveredTV] {
        model.discovered.filter { d in !model.pairedTVs.contains { $0.id == d.id } }
    }

    private var noTVHelp: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label("No TV found", systemImage: "wifi.exclamationmark").font(.headline)
                Text("Check these, then tap Scan Again:").font(.subheadline)
                VStack(alignment: .leading, spacing: 6) {
                    Text("• The TV is on and is an Android TV, Google TV, Roku, Samsung or LG.")
                    Text("• Your iPhone and the TV are on the same Wi-Fi network.")
                    Text("• It is not a guest network. Guest networks often block devices from seeing each other (client isolation), which also blocks adding by IP address. Use the main network.")
                    Text("• Local Network is allowed for this app: Settings → Privacy & Security → Local Network → TCL Remote.")
                    Text("• You can still try Add TV Manually with the TV's IP address if the router blocks discovery but not connections.")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.discovered.isEmpty {
                        HStack(spacing: 12) {
                            if model.isSearching { ProgressView() }
                            Text(model.isSearching ? "Searching for TVs…" : "No TVs found")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(unpairedDiscovered) { tv in
                        Button {
                            model.add(tv)
                        } label: {
                            HStack {
                                Image(systemName: tv.platform == .androidTV ? "tv" : "tv.and.mediabox").font(.title2).frame(width: 36)
                                VStack(alignment: .leading) {
                                    Text(tv.name).font(.headline)
                                    Text("\(tv.platform.displayName) · \(tv.host ?? "Resolving…")").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }
                        .disabled(tv.host == nil)
                    }
                } footer: {
                    if let err = model.pairingError { Text(err).foregroundStyle(.red) }
                }
                if !model.isSearching && unpairedDiscovered.isEmpty { noTVHelp }
                Section {
                    Button("Scan Again") { model.startDiscovery() }
                    Button("Add TV Manually") { showManual = true }
                }
            }
            .navigationTitle(model.isAddingTV ? "Add TV" : "TV Remote")
            .toolbar {
                if model.isAddingTV { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelAddingTV() } } }
            }
            .onAppear { model.startDiscovery() }
            .alert("Add TV Manually", isPresented: $showManual) {
                TextField("192.168.1.37", text: $manualIP).keyboardType(.numbersAndPunctuation)
                Button("Pair") {
                    let ip = manualIP.trimmingCharacters(in: .whitespaces)
                    if !ip.isEmpty { model.addManually(host: ip) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Enter the TV's IP address (Settings → Network on the TV). Works for Android TV, Google TV, Roku, Samsung and LG.")
            }
            .overlay {
                if model.isPairingBusy && model.pairingTarget == nil { ProgressView("Contacting TV…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) }
            }
        }
    }
}
