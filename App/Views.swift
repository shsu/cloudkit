import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Bindable var model: VaultModel

    var body: some View {
        Group {
            switch model.phase {
            case .setup: PinView(model: model, isNew: true)
            case .locked: PinView(model: model, isNew: false)
            case .unlocked:
                BrowserView(model: model)
                    .overlay { if let item = model.viewing { MediaView(model: model, item: item).id(item.id) } }
            }
        }
        .alert("Vault", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

struct PinView: View {
    let model: VaultModel
    let isNew: Bool
    @State private var pin = ""
    @State private var again = ""

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.largeTitle).accessibilityHidden(true)
            Text(isNew ? "Choose a 6-digit PIN" : "Enter your PIN").font(.title2)
            field("PIN", $pin)
            if isNew { field("PIN again", $again) }
            Button(isNew ? "Set PIN" : "Unlock", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(pin.count != 6 || (isNew && pin != again))
            if !isNew {
                Button("Use Face ID or Touch ID") { Task { await model.unlockWithBiometrics() } }
                Button("Forgot PIN?") { model.forgotPIN() }.font(.footnote)
            }
        }
        .padding()
        .frame(maxWidth: 320, maxHeight: .infinity)
        .id(isNew)
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.center)
            .onSubmit(submit)
            #if os(iOS)
                .keyboardType(.numberPad)
            #endif
    }

    private func submit() {
        let entered = pin
        guard entered.count == 6, !isNew || entered == again else { return }
        (pin, again) = ("", "")
        Task { if isNew { await model.setPIN(entered) } else { await model.unlock(pin: entered) } }
    }
}

struct BrowserView: View {
    nonisolated enum Route: Hashable {
        case folder(String)
        case trash
    }
    enum Pick {
        case add(to: String)
        case export([String])
    }
    enum Naming {
        case newFolder(in: String)
        case rename(Item)
    }

    @Bindable var model: VaultModel
    @State private var path: [Route] = []
    @State private var pick = Pick.add(to: Tree.root)
    @State private var picking = false
    @State private var pickingPhotos = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: Item?
    /// Set only on the Mac.
    @State private var isSelecting = false
    @State private var selection: Set<String> = []

    private var here: String {
        if case .folder(let id) = path.last { id } else { Tree.root }
    }

    private var isAdding: Bool {
        if case .add = pick { true } else { false }
    }

    var body: some View {
        NavigationStack(path: $path) {
            folder(Tree.root)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .folder(let id): folder(id)
                    case .trash: trash
                    }
                }
        }
        .safeAreaInset(edge: .bottom) {
            if let activity = model.activity {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(activity)
                }.padding(8).background(.bar, in: .capsule).padding(.bottom, 8)
            }
        }
        .quickLookPreview($model.preview)
        .sheet(item: $model.details) { DetailsView(item: $0) }
        .onChange(of: path) { endSelection() }
        .photosPicker(isPresented: $pickingPhotos, selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: picked) {
            let (items, folder) = (picked, here)
            guard !items.isEmpty else { return }
            picked = []
            Task { await addPhotos(items, to: folder) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: isAdding ? [.data] : [.folder], allowsMultipleSelection: isAdding) { result in
            guard case .success(let urls) = result else { return }
            Task {
                switch pick {
                case .add(let folder): await model.add(urls, to: folder)
                case .export(let ids): if let url = urls.first { await model.export(ids, to: url) }
                }
            }
        }
        .alert("Name", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { task in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { save(task) }
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")” forever? This can’t be undone.",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting
        ) { item in
            Button("Delete Forever", role: .destructive) { Task { await model.deleteForever(item) } }
        }
    }

    private func folder(_ id: String) -> some View {
        let items = model.tree.children(of: id)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 16) {
                ForEach(items) { item in
                    cell(item)
                }
            }
            .padding()
        }
        .overlay { if items.isEmpty, model.activity == nil { ContentUnavailableView("No Files", systemImage: "folder") } }
        .navigationTitle(model.tree.items[id]?.name ?? "Vault")
        .refreshable { await model.refresh() }
        #if os(macOS)
            .dropDestination(for: URL.self) { urls, _ in
                Task { await model.add(urls, to: id) }
                return true
            }
        #endif
        .toolbar {
            Menu("Add", systemImage: "plus") {
                Button("Photos and Videos…") { pickingPhotos = true }
                Button("Files…") { (pick, picking) = (.add(to: here), true) }
            }
            .disabled(model.activity != nil)
            Menu("More", systemImage: "ellipsis.circle") {
                Button("New Folder…") { (name, naming) = ("", .newFolder(in: here)) }
                Button("Refresh") { Task { await model.refresh() } }
                Button("Recently Deleted") { path.append(.trash) }
                Section("Storage: \(model.tree.usage.bytes.formatted(.byteCount(style: .file))) in \(model.tree.usage.files) files") {
                    Button("Export Everything…") { export(model.tree.children(of: Tree.root).map(\.id)) }
                }
            }
            Button("Lock", systemImage: "lock") { model.lock() }
            #if os(macOS)
                Button(isSelecting ? "Done" : "Select") { if isSelecting { endSelection() } else { isSelecting = true } }
                if isSelecting {
                    Button("Select All") { selection = Set(items.map(\.id)) }
                    Group {
                        Menu("Move To") {
                            ForEach(model.tree.moveTargets(for: selection), id: \.id) { target in
                                Button(target.path) { onSelection { await model.move($0, to: target.id) } }
                            }
                        }
                        Button("Export…") { export(Array(selection)) }
                        Button("Delete", role: .destructive) { onSelection { await model.moveToTrash($0) } }
                    }
                    .disabled(selection.isEmpty || model.activity != nil)
                }
            #endif
        }
    }

    private func onSelection(_ act: @escaping (Set<String>) async -> Void) {
        let ids = selection
        endSelection()
        Task { await act(ids) }
    }

    private func endSelection() { (isSelecting, selection) = (false, []) }

    @ViewBuilder private func cell(_ item: Item) -> some View {
        // Folders, photos and recordings open during an upload. Other files wait, because both use the same progress line.
        let button = Button {
            tap(item)
        } label: {
            ItemCell(model: model, item: item, isSelected: selection.contains(item.id))
        }
        .buttonStyle(.plain)
        .disabled(model.activity != nil && item.media == nil && !item.isFolder && !isSelecting)
        #if os(iOS)
            if item.media == .video {
                button.contextMenu {
                    menu(item)
                } preview: {
                    VideoPreview(model: model, item: item)
                        .aspectRatio(CGFloat(item.info?.width ?? 16) / CGFloat(max(item.info?.height ?? 9, 1)), contentMode: .fit)
                        .frame(width: 320)
                }
            } else {
                button.contextMenu { menu(item) }
            }
        #else
            button.contextMenu { menu(item) }
        #endif
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        Button("Details") { model.details = item }
        Button("Rename…") { (name, naming) = (item.name, .rename(item)) }
        Button("Export…") { export([item.id]) }
        Button("Delete", role: .destructive) { Task { await model.moveToTrash(item) } }
    }

    private func tap(_ item: Item) {
        #if os(macOS)
            if isSelecting || NSEvent.modifierFlags.contains(.command) {
                isSelecting = true
                selection.formSymmetricDifference([item.id])
                return
            }
        #endif
        if item.isFolder { path.append(.folder(item.id)) } else { Task { await model.show(item) } }
    }

    private var trash: some View {
        List(model.tree.trash) { item in
            HStack {
                Label(item.name, systemImage: item.isFolder ? "folder" : "doc")
                Spacer()
                Button("Restore") { Task { await model.restore(item) } }
                Button("Delete Forever", role: .destructive) { deleting = item }
            }
            .buttonStyle(.borderless)
        }
        .overlay { if model.tree.trash.isEmpty { ContentUnavailableView("Nothing Deleted", systemImage: "trash") } }
        .navigationTitle("Recently Deleted")
    }

    private func addPhotos(_ items: [PhotosPickerItem], to folder: String) async {
        var files: [URL] = []
        for item in items { if let media = try? await item.loadTransferable(type: PickedMedia.self) { files.append(media.file) } }
        await model.addPicked(files, to: folder)
        if files.count < items.count, model.phase == .unlocked {
            model.message = "\(items.count - files.count) of \(items.count) couldn’t be read from Photos.\n" + (model.message ?? "")
        }
    }

    private func export(_ ids: [String]) { (pick, picking) = (.export(ids), true) }

    private func save(_ task: Naming) {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return }
        Task {
            switch task {
            case .newFolder(let folder): await model.addFolder(named: wanted, in: folder)
            case .rename(let item): await model.rename(item, to: wanted)
            }
        }
    }
}

struct DetailsView: View {
    let item: Item
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section(item.name) {
                if !item.isFolder { LabeledContent("Size", value: item.size.formatted(.byteCount(style: .file))) }
                LabeledContent("Added", value: item.added.formatted(date: .abbreviated, time: .shortened))
                if let info = item.info {
                    if let seconds = info.duration {
                        LabeledContent("Length", value: lengthText(seconds))
                        LabeledContent("Average bitrate", value: bitrateText(Double(item.size) * 8 / seconds))
                    }
                    if let width = info.width, let height = info.height { LabeledContent("Resolution", value: "\(width) × \(height)") }
                    if let codec = info.video { LabeledContent("Video codec", value: codec) }
                    if let codec = info.audio { LabeledContent("Audio codec", value: codec) }
                }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .formStyle(.grouped)
        .presentationDetents([.medium, .large])
        #if os(macOS)
            .frame(width: 380, height: 360)
        #endif
    }
}

struct ItemCell: View {
    let model: VaultModel
    let item: Item
    let isSelected: Bool
    #if os(macOS)
        @State private var isHovering = false
        @State private var isPreviewing = false
    #endif

    private var symbol: String {
        if item.isFolder { return "folder.fill" }
        return switch item.media {
        case .photo: "photo"
        case .video: "film"
        case .audio: "waveform"
        case nil: "doc"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data = model.thumbnails[item.id] {
                        DataImage(data: data).scaledToFill()
                    } else {
                        Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                    }
                }
                .overlay { if item.media == .video { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 4) } }
                #if os(macOS)
                    .overlay { if isPreviewing, model.viewing == nil { VideoPreview(model: model, item: item) } }
                #endif
                .overlay(alignment: .bottomTrailing) {
                    if let seconds = item.info?.duration {
                        Text(lengthText(seconds)).font(.caption2).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 2).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).padding(4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected { Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white, .tint).padding(4) }
                }
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 8))
            Text(item.name).font(.caption).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityValue(item.info?.duration.map(lengthText) ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task { await model.wantThumbnail(item) }
        #if os(macOS)
            .onHover { isHovering = $0 }
            .task(id: isHovering) {
                isPreviewing = false
                guard isHovering, item.media == .video else { return }
                try? await Task.sleep(for: .milliseconds(600))  // so crossing the grid doesn't start every video
                isPreviewing = !Task.isCancelled
            }
        #endif
    }
}
