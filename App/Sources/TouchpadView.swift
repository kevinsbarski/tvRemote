import SwiftUI
import TVRemoteKit

/// Swipe to navigate, tap for OK, hold a swipe to keep scrolling.
struct TouchpadView: View {
    @Environment(AppModel.self) private var model
    @State private var held: RemoteKey?
    @State private var repeater: Task<Void, Never>?
    @State private var fired = false

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: 28).fill(.quaternary.opacity(0.6))
                VStack(spacing: 6) {
                    Image(systemName: "hand.draw").font(.largeTitle)
                    Text("Swipe to navigate").font(.headline)
                    Text("Tap = OK · hold after a swipe to scroll").font(.caption).foregroundStyle(.secondary)
                }
                .foregroundStyle(.secondary)
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let dx = g.translation.width, dy = g.translation.height
                    guard max(abs(dx), abs(dy)) > 28 else { return }
                    let key: RemoteKey = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
                    if held != key {
                        held = key
                        fired = true
                        model.tap(key)
                        repeater?.cancel()
                        repeater = Task {
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            while !Task.isCancelled { model.tap(key); try? await Task.sleep(nanoseconds: 140_000_000) }
                        }
                    }
                }
                .onEnded { g in
                    repeater?.cancel(); repeater = nil; held = nil
                    if !fired, abs(g.translation.width) < 10, abs(g.translation.height) < 10 { model.tap(.center) }
                    fired = false
                })
            .padding(.horizontal)
            .frame(maxHeight: .infinity)

            HStack(spacing: 28) {
                RemoteButton(icon: "arrow.uturn.backward", key: .back)
                RemoteButton(icon: "house", key: .home)
                RemoteButton(icon: "playpause.fill", key: .playPause)
            }
        }
        .padding(.vertical)
    }
}
