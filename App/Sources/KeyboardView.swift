import SwiftUI
import TVRemoteKit

/// Type on the iPhone keyboard instead of the TV's on-screen one.
/// Open a search box on the TV first so it requests text input.
struct KeyboardView: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Text("Open a search field on the TV, then type here.").font(.callout).foregroundStyle(.secondary).padding(.top)
            TextField("Search TV…", text: $text)
                .focused($focused)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.search)
                .onChange(of: text) { _, new in model.type(new) }
                .onSubmit { model.tap(.enter) }
                .padding(.horizontal)
            HStack(spacing: 16) {
                Button("Delete") { model.tap(.delete); if !text.isEmpty { text.removeLast() } }
                Button("Enter") { model.tap(.enter) }
                Button("Clear") { text = "" }
            }
            .buttonStyle(.bordered)
            Spacer()
        }
        .onAppear { focused = true }
    }
}
