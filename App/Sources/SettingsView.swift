import SwiftUI
import TVRemoteKit

/// Manage paired TVs: switch, rename, forget, add.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: PairedTV?
    @State private var newName = ""
    @State private var forgetting: PairedTV?

    var body: some View {
        NavigationStack {
            List {
                Section("My TVs") {
                    ForEach(model.pairedTVs) { tv in
                        Button {
                            model.select(tv.id)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tv.title).font(.headline)
                                    Text("\(tv.platform.displayName) · \(tv.host)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if tv.id == model.selectedID { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .foregroundStyle(.primary)
                        .swipeActions {
                            Button("Forget", role: .destructive) { forgetting = tv }
                            Button("Rename") { newName = tv.title; renaming = tv }.tint(.blue)
                        }
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { newName = tv.title; renaming = tv }
                            Button("Forget", systemImage: "trash", role: .destructive) { forgetting = tv }
                        }
                    }
                    Button("Add TV", systemImage: "plus") {
                        dismiss()
                        model.startAddingTV()
                    }
                }
                if model.pairedTV != nil {
                    Section {
                        if let app = model.currentApp { LabeledContent("Current app", value: app) }
                        Button("Reconnect") { model.select(model.selectedID ?? ""); dismiss() }
                    } header: { Text("Current TV") }
                }
                Section { Text("Swipe a TV to rename or forget it, or press and hold.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("TVs")
            .toolbar { Button("Done") { dismiss() } }
            .alert("Rename TV", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Living Room", text: $newName)
                Button("Save") { if let tv = renaming { model.rename(tv, to: newName) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .confirmationDialog("Forget \(forgetting?.title ?? "TV")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible) {
                Button("Forget TV", role: .destructive) { if let tv = forgetting { model.forget(tv) }; forgetting = nil }
            }
        }
    }
}
