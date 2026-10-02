import SwiftUI
import TVRemoteKit

struct RemoteView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = 0
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Picker("Mode", selection: $tab) {
                Text("Remote").tag(0)
                Text("Touchpad").tag(1)
                Text("Keyboard").tag(2)
                Text("Apps").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            if model.connection == .connected, model.tvIsOn == false { offBanner }

            Group {
                switch tab {
                case 0: DPadRemote()
                case 1: TouchpadView()
                case 2: KeyboardView()
                default: AppsView()
                }
            }
            .frame(maxHeight: .infinity)

            if tab < 2 { VolumeBar().padding(.bottom, 8) }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Menu {
                    ForEach(model.pairedTVs) { tv in
                        Button {
                            model.select(tv.id)
                        } label: {
                            if tv.id == model.selectedID { Label(tv.title, systemImage: "checkmark") } else { Text(tv.title) }
                        }
                    }
                    Divider()
                    Button("Manage TVs…", systemImage: "list.bullet") { showSettings = true }
                    Button("Add TV…", systemImage: "plus") { model.startAddingTV() }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.pairedTV?.title ?? "TV").font(.headline)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                    .foregroundStyle(.primary)
                }
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { model.tap(.wakeup) } label: {
                Image(systemName: "sun.max").font(.title3).frame(width: 44, height: 44)
            }
            .buttonStyle(.bordered).tint(.green).clipShape(Circle())
            .accessibilityLabel("Wake TV")
            Button { model.tap(.power) } label: {
                Image(systemName: "power").font(.title3).frame(width: 44, height: 44)
            }
            .buttonStyle(.bordered).tint(.red).clipShape(Circle())
            .accessibilityLabel("Power")
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
            }
        }
        .padding()
    }

    private var offBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "tv.slash").font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("TV is off").font(.headline)
                Text("It is in standby. Tap Wake to turn it on.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Wake") { model.tap(.wakeup) }.buttonStyle(.borderedProminent).tint(.green)
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 14))
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private var statusColor: Color {
        switch model.connection {
        case .connected: model.tvIsOn == false ? .gray : .green
        case .connecting, .idle: .orange
        case .failed: .red
        }
    }

    private var statusText: String {
        switch model.connection {
        case .connected where model.tvIsOn == false: "TV is off (standby)"
        case .connected: "Connected" + (model.currentApp.map { " · \(model.appName(for: $0))" } ?? "")
        case .connecting, .idle: "Connecting…"
        case .failed(let m): "Can't reach TV · \(m)"
        }
    }
}

// MARK: - Button helpers

struct RemoteButton: View {
    @Environment(AppModel.self) private var model
    let icon: String
    let key: RemoteKey
    var repeats = false
    @State private var timer: Task<Void, Never>?

    var body: some View {
        Image(systemName: icon)
            .font(.title2)
            .frame(width: 64, height: 64)
            .background(.quaternary, in: Circle())
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard timer == nil else { return }
                    model.tap(key)
                    guard repeats else { timer = Task {}; return }
                    timer = Task {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        while !Task.isCancelled {
                            model.tap(key)
                            try? await Task.sleep(nanoseconds: 120_000_000)
                        }
                    }
                }
                .onEnded { _ in timer?.cancel(); timer = nil })
    }
}

struct DPadRemote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 4)
            ZStack {
                Circle().fill(.quaternary.opacity(0.5)).frame(width: 250, height: 250)
                VStack(spacing: 0) {
                    arrow("chevron.up", .up)
                    HStack(spacing: 0) {
                        arrow("chevron.left", .left)
                        Button { model.tap(.center) } label: {
                            Text("OK").font(.headline).frame(width: 84, height: 84).background(.tint, in: Circle()).foregroundStyle(.white)
                        }
                        arrow("chevron.right", .right)
                    }
                    arrow("chevron.down", .down)
                }
            }
            HStack(spacing: 28) {
                RemoteButton(icon: "arrow.uturn.backward", key: .back)
                RemoteButton(icon: "house", key: .home)
                RemoteButton(icon: "speaker.slash", key: .volumeMute)
            }
            HStack(spacing: 28) {
                RemoteButton(icon: "backward.fill", key: .rewind)
                RemoteButton(icon: "playpause.fill", key: .playPause)
                RemoteButton(icon: "forward.fill", key: .fastForward)
            }
            HStack(spacing: 28) {
                RemoteButton(icon: "chevron.up.circle", key: .channelUp)
                RemoteButton(icon: "line.3.horizontal", key: .menu)
                RemoteButton(icon: "chevron.down.circle", key: .channelDown)
            }
            Spacer(minLength: 4)
        }
    }

    private func arrow(_ icon: String, _ key: RemoteKey) -> some View {
        RemoteButton(icon: icon, key: key, repeats: true).scaleEffect(0.9)
    }
}

struct VolumeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 18) {
            RemoteButton(icon: "minus", key: .volumeDown, repeats: true).scaleEffect(0.8)
            VStack(spacing: 2) {
                if let v = model.volume {
                    Text(v.muted ? "Muted" : "\(v.level)").font(.title3.monospacedDigit().bold())
                    ProgressView(value: Double(v.level), total: Double(max(v.max, 1))).frame(width: 110)
                } else {
                    Text("Volume").foregroundStyle(.secondary)
                }
            }
            RemoteButton(icon: "plus", key: .volumeUp, repeats: true).scaleEffect(0.8)
        }
    }
}
