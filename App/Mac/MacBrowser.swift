import CoreTransferable
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct BrowserView: View {
    nonisolated enum Route: Hashable {
        case folder(String)
        case trash
    }

    @Bindable var model: VaultModel
    @State private var path: [Route] = []
    @State private var deleting: Item?

    var body: some View {
        NavigationStack(path: $path) {
            FolderView(model: model, id: Tree.root, path: $path)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .folder(let id): FolderView(model: model, id: id, path: $path)
                    case .trash: trash
                    }
                }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let activity = model.activity { ProgressLine(text: activity) }
                if let progress = model.imports.progress { ProgressLine(text: progress, cancel: model.imports.cancel) }
            }
        }
        .quickLookPreview($model.preview)
        .sheet(item: $model.details) { DetailsView(item: $0).frame(width: 380, height: 360) }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")” forever? This can’t be undone.",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting
        ) { item in
            Button("Delete Forever", role: .destructive) { Task { await model.deleteForever(item) } }
        }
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
}

private struct ProgressLine: View {
    let text: String
    var cancel: (() -> Void)?

    var body: some View {
        HStack {
            ProgressView().controlSize(.small)
            Text(text).monospacedDigit()
            if let cancel { Button("Cancel Import", action: cancel) }
        }
        .padding(8)
        .background(.bar, in: .capsule)
        .padding(.bottom, 8)
    }
}

/// An item of the vault while it is dragged. It holds no name, and other apps can't see it.
nonisolated struct DraggedItem: Codable, Identifiable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        // A type of our own would need an entry in Info.plist.
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

/// What can land on a folder. One type for both, so that a file from Finder doesn't have to find its way past the folder to the grid.
nonisolated enum Dropped: Transferable {
    case file(URL)
    case item(DraggedItem)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (file: URL) in Dropped.file(file) })
        ProxyRepresentation(importing: { (item: DraggedItem) in Dropped.item(item) })
    }
}

/// One open folder, and everything that adds to it or changes its items.
private struct FolderView: View {
    enum Pick {
        case add
        case export([String])
    }
    enum Naming {
        case newFolder
        case rename(Item)
    }

    let model: VaultModel
    let id: String
    @Binding var path: [BrowserView.Route]
    @State private var pick = Pick.add
    @State private var picking = false
    @State private var pickingPhotos = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    /// The IDs in the grid. The selection never holds any others.
    @State private var shown: Set<String> = []

    private var isAdding: Bool {
        if case .add = pick { true } else { false }
    }

    var body: some View {
        FolderGrid(model: model, folder: id, listed: keepSelection, cell: cell)
            .dragContainer(for: DraggedItem.self) { ids in ids.map { DraggedItem(id: $0) } }
            .dragContainerSelection(Array(selection))
            .dropDestination(for: URL.self) { urls, _ in
                Task { await model.add(urls, to: id) }
            }
            .toolbar {
                Menu("Add", systemImage: "plus") {
                    Button("Photos and Videos…") { pickingPhotos = true }
                    Button("Files and Folders…") { (pick, picking) = (.add, true) }
                }
                .disabled(model.activity != nil)
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("New Folder…") { (name, naming) = ("", .newFolder) }
                    Button("Refresh") { Task { await model.refresh() } }
                    Button("Recently Deleted") { path.append(.trash) }
                    ClearCacheButton(model: model)
                    Section("Storage: \(model.tree.usage.bytes.formatted(.byteCount(style: .file))) in \(model.tree.usage.files) files") {
                        Button("Export Everything…") { export(model.tree.children(of: Tree.root).map(\.id)) }
                    }
                }
                Button("Lock", systemImage: "lock") { model.lock() }
                Button(isSelecting ? "Done" : "Select") { if isSelecting { endSelection() } else { isSelecting = true } }
                if isSelecting {
                    Button("Select All") { selection = shown }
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
            }
            .onChange(of: path) { endSelection() }
            .photosPicker(isPresented: $pickingPhotos, selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: picked) {
                let items = picked
                guard !items.isEmpty else { return }
                picked = []
                Task { await addPhotos(items) }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: isAdding ? [.data, .folder] : [.folder], allowsMultipleSelection: isAdding) { result in
                guard case .success(let urls) = result else { return }
                Task {
                    switch pick {
                    case .add: await model.add(urls, to: id)
                    case .export(let ids): if let url = urls.first { await model.export(ids, to: url) }
                    }
                }
            }
            .alert("Name", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { task in
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") { save(task) }
            }
    }

    private func onSelection(_ act: @escaping (Set<String>) async -> Void) {
        let ids = selection
        endSelection()
        Task { await act(ids) }
    }

    private func keepSelection(of ids: Set<String>, isNewPlace: Bool) {
        shown = ids
        if isNewPlace { endSelection() } else { selection.formIntersection(ids) }
    }

    private func endSelection() { (isSelecting, selection) = (false, []) }

    private func cell(_ item: Item, _ folderPath: String?) -> some View {
        // Files that aren't media wait for the work in the progress line, because opening them uses the same line. An import has its own.
        let isWaiting = model.activity != nil && item.media == nil && !item.isFolder && !isSelecting
        // Not a button, because a button on the Mac keeps the drag for itself.
        return MacCell(model: model, item: item, path: folderPath, isSelected: selection.contains(item.id))
            .opacity(isWaiting ? 0.5 : 1)
            .onTapGesture { if !isWaiting { tap(item) } }
            .focusable(interactions: .activate)
            .onKeyPress(.space) {
                if !isWaiting { tap(item) }
                return .handled
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if !isWaiting { tap(item) } }
            .draggable(containerItemID: item.id)
            .dropDestination(for: Dropped.self, isEnabled: item.isFolder) { dropped, _ in drop(dropped, on: item) }
            .contextMenu { menu(item) }
    }

    /// Moves items of the vault into the folder, and adds files from Finder to it.
    private func drop(_ dropped: [Dropped], on folder: Item) {
        var (files, ids): ([URL], Set<String>) = ([], [])
        for one in dropped {
            switch one {
            case .file(let file): files.append(file)
            case .item(let item): ids.insert(item.id)
            }
        }
        if !files.isEmpty { Task { await model.add(files, to: folder.id) } }
        // For example, a folder can't go into itself. After a lock, nothing can.
        guard !ids.isEmpty, model.tree.moveTargets(for: ids).contains(where: { $0.id == folder.id }) else { return }
        if ids == selection { endSelection() }
        Task { await model.move(ids, to: folder.id) }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        Button("Details") { model.details = item }
        Button("Rename…") { (name, naming) = (item.name, .rename(item)) }
        Button("Export…") { export([item.id]) }
        Button("Delete", role: .destructive) { Task { await model.moveToTrash(item) } }
    }

    private func tap(_ item: Item) {
        if isSelecting || NSEvent.modifierFlags.contains(.command) {
            isSelecting = true
            selection.formSymmetricDifference([item.id])
            return
        }
        if item.isFolder { path.append(.folder(item.id)) } else { Task { await model.show(item) } }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        await model.addPicked(items.count, to: id) {
            var files: [URL] = []
            for item in items where !Task.isCancelled {
                if let media = try? await item.loadTransferable(type: PickedMedia.self) { files.append(media.file) }
            }
            return files
        }
    }

    private func export(_ ids: [String]) { (pick, picking) = (.export(ids), true) }

    private func save(_ task: Naming) {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return }
        Task {
            switch task {
            case .newFolder: await model.addFolder(named: wanted, in: id)
            case .rename(let item): await model.rename(item, to: wanted)
            }
        }
    }
}

/// Plays a preview while the pointer rests on a video.
private struct MacCell: View {
    let model: VaultModel
    let item: Item
    let path: String?
    let isSelected: Bool
    @State private var isHovering = false
    @State private var isPreviewing = false

    var body: some View {
        ItemCell(model: model, item: item, path: path, isSelected: isSelected, isPreviewing: isPreviewing)
            .onHover { isHovering = $0 }
            .task(id: isHovering) {
                isPreviewing = false
                guard isHovering, item.media == .video else { return }
                try? await Task.sleep(for: .milliseconds(600))  // so crossing the grid doesn't start every video
                isPreviewing = !Task.isCancelled
            }
    }
}
