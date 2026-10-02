import SwiftUI
import TVRemoteKit

/// Per-TV launcher. Tap to open an app; Edit to add, remove, reorder or change links.
struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var draft: AppShortcut?
    @State private var isNew = false
    @State private var confirmReset = false
    @State private var installed: [InstalledApp] = []

    private var platform: TVPlatform { model.pairedTV?.platform ?? .androidTV }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
                    .padding(.horizontal)
            }
            if editing { editor } else { grid }
        }
        .sheet(item: $draft) { item in
            ShortcutEditor(shortcut: item, isNew: isNew, platform: platform) { saved in
                upsert(saved)
            }
        }
        .confirmationDialog("Restore the default apps for this TV?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) { model.resetShortcuts() }
        }
        .task(id: editing) {
            guard editing, model.capabilities.contains(.installedApps) else { return }
            installed = await model.installedApps()
        }
    }

    private func upsert(_ app: AppShortcut) {
        if let i = model.shortcuts.firstIndex(where: { $0.id == app.id }) { model.shortcuts[i] = app } else { model.shortcuts.append(app) }
        model.saveShortcuts()
    }

    private var grid: some View {
        ScrollView {
            if model.shortcuts.isEmpty {
                Text("No apps yet. Tap Edit to add one.").foregroundStyle(.secondary).padding(.top, 40)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                ForEach(model.shortcuts) { app in
                    Button { model.launch(app.link) } label: {
                        VStack(spacing: 10) {
                            Image(systemName: app.icon).font(.system(size: 34))
                            Text(app.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 100)
                        .background(.quaternary, in: .rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }

    private var editor: some View {
        List {
            Section {
                ForEach(model.shortcuts) { app in
                    Button {
                        isNew = false
                        draft = app
                    } label: {
                        HStack {
                            Image(systemName: app.icon).frame(width: 30)
                            VStack(alignment: .leading) {
                                Text(app.name)
                                Text(app.link).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { model.shortcuts.remove(atOffsets: $0); model.saveShortcuts() }
                .onMove { model.shortcuts.move(fromOffsets: $0, toOffset: $1); model.saveShortcuts() }
            } footer: {
                Text(platform.launchHint)
            }

            let notAdded = installed.filter { app in !model.shortcuts.contains { $0.link == app.id } }
            if !notAdded.isEmpty {
                Section("Installed on this TV") {
                    ForEach(notAdded) { app in
                        Button {
                            upsert(AppShortcut(name: app.name, link: app.id, icon: "app.fill"))
                        } label: {
                            Label(app.name, systemImage: "plus.circle")
                        }
                    }
                }
            }

            Section {
                Button("Add App", systemImage: "plus") {
                    isNew = true
                    draft = AppShortcut(name: "", link: "")
                }
                Button("Restore Defaults", systemImage: "arrow.counterclockwise", role: .destructive) { confirmReset = true }
            }
        }
        .environment(\.editMode, .constant(.active))
    }
}

private struct ShortcutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var shortcut: AppShortcut
    let isNew: Bool
    let platform: TVPlatform
    let onSave: (AppShortcut) -> Void

    private var canSave: Bool {
        !shortcut.name.trimmingCharacters(in: .whitespaces).isEmpty && !shortcut.link.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("YouTube", text: $shortcut.name) }
                Section {
                    TextField(platform.launchPlaceholder, text: $shortcut.link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(platform == .androidTV ? .URL : .asciiCapable)
                } header: { Text(platform.launchLabel) } footer: {
                    Text(platform.launchHint)
                }
                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 14) {
                        ForEach(AppShortcut.icons, id: \.self) { name in
                            Image(systemName: name)
                                .font(.title3)
                                .frame(width: 40, height: 40)
                                .background(shortcut.icon == name ? Color.accentColor.opacity(0.3) : .clear, in: Circle())
                                .onTapGesture { shortcut.icon = name }
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Add App" : "Edit App")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        shortcut.name = shortcut.name.trimmingCharacters(in: .whitespaces)
                        shortcut.link = shortcut.link.trimmingCharacters(in: .whitespaces)
                        onSave(shortcut)
                        dismiss()
                    }.disabled(!canSave)
                }
            }
        }
    }
}

private extension TVPlatform {
    var launchLabel: String {
        switch self {
        case .androidTV: "Link"
        case .roku: "Channel ID"
        case .samsung, .lg: "App ID"
        }
    }

    var launchPlaceholder: String {
        switch self {
        case .androidTV: "https://www.youtube.com"
        case .roku: "837"
        case .samsung: "111299001912"
        case .lg: "youtube.leanback.v4"
        }
    }

    var launchHint: String {
        switch self {
        case .androidTV: "Web links such as https://www.youtube.com or an app's own scheme such as crunchyroll:// work best."
        case .roku: "On Roku each button opens a channel by its ID. Pick from the channels installed on this TV."
        case .samsung: "On Samsung each button opens an app by its ID. Pick from the installed apps if the TV lists them; some newer models do not."
        case .lg: "On LG each button opens an app by its webOS ID. Pick from the apps installed on this TV."
        }
    }
}
