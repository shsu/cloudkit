import CoreTransferable
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct BrowserView: View {
    @Bindable var model: VaultModel
    @State private var state = BrowserState()
    @State private var deleting: Item?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack(path: $state.path) {
                FolderView(model: model, state: state, route: .folder(Tree.root))
                    .navigationDestination(for: BrowserState.Route.self) { route in
                        // The ID ends a search when the sidebar opens another place.
                        if route == .trash { trash } else { FolderView(model: model, state: state, route: route).id(route) }
                    }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if let activity = model.activity { ProgressLine(text: activity) }
                    if let progress = model.imports.progress { ProgressLine(text: progress, cancel: model.imports.cancel) }
                }
            }
        }
        .focusedSceneValue(state)
        .quickLookPreview($model.preview)
        .sheet(item: $model.details) { DetailsView(item: $0).frame(width: 380, height: 360) }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")” forever? This can’t be undone.",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting
        ) { item in
            Button("Delete Forever", role: .destructive) { Task { await model.deleteForever(item) } }
        }
    }

    /// Dropping something on Vault takes it out of its folder.
    private var sidebar: some View {
        List(selection: $state.place) {
            place("Vault", "lock.rectangle", Tree.root)
            Label("Favorites", systemImage: "heart").tag(BrowserState.Route.favorites)
            Label("Recently Deleted", systemImage: "trash").tag(BrowserState.Route.trash)
            Section("Folders") {
                OutlineGroup(folders(in: Tree.root, levels: Tree.levels), children: \.inside) { place($0.name, "folder", $0.folder) }
            }
        }
        .navigationSplitViewColumnWidth(min: 160, ideal: 200)
    }

    private struct Folder: Identifiable {
        let folder: String
        let name: String
        /// Nil without folders, so that the row has no arrow.
        let inside: [Folder]?
        var id: BrowserState.Route { .folder(folder) }  // what a click selects
    }

    private func folders(in parent: String, levels: Int) -> [Folder] {
        guard levels > 0 else { return [] }
        return model.tree.children(of: parent).filter(\.isFolder).map {
            let inside = folders(in: $0.id, levels: levels - 1)
            return Folder(folder: $0.id, name: $0.name, inside: inside.isEmpty ? nil : inside)
        }
    }

    private func place(_ name: String, _ symbol: String, _ folder: String) -> some View {
        Label(name, systemImage: symbol)
            .tag(BrowserState.Route.folder(folder))
            .dropDestination(for: Dropped.self) { dropped, _ in model.drop(dropped, on: folder) }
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

extension VaultModel {
    /// Moves items of the vault into the folder, and adds files from Finder to it.
    fileprivate func drop(_ dropped: [Dropped], on folder: String) {
        var (files, ids): ([URL], Set<String>) = ([], [])
        for one in dropped {
            switch one {
            case .file(let file): files.append(file)
            case .item(let item): ids.insert(item.id)
            }
        }
        if !files.isEmpty { Task { await add(files, to: folder) } }
        // For example, a folder can't go into itself. After a lock, nothing can.
        guard !ids.contains(folder) else { return }  // let go where it was picked up
        guard !tree.isTooDeep(ids, in: folder) else {
            message = "The vault has two levels of folders, and this would make a third."
            return
        }
        guard !ids.isEmpty, tree.moveTargets(for: ids).contains(where: { $0.id == folder }) else { return }
        Task { await move(ids, to: folder) }
    }
}

/// One open folder or the favorites, and everything that adds to it or changes its items.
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
    let state: BrowserState
    let route: BrowserState.Route
    @State private var pick = Pick.add
    @State private var picking = false
    @State private var pickingPhotos = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var finds = 0
    @State private var isSelecting = false
    /// Never holds an ID that isn't in the grid.
    @State private var selection: Set<String> = []

    private var isFavorites: Bool { route == .favorites }
    private var id: String { if case .folder(let id) = route { id } else { Tree.root } }

    private var isAdding: Bool {
        if case .add = pick { true } else { false }
    }

    var body: some View {
        FolderGrid(
            model: model, folder: id, minimum: 160, hint: isFavorites ? Text("Choose the heart of a file to see it here") : nil, isFavorites: isFavorites,
            finds: finds, listed: keepSelection, cell: cell
        )
        .dragContainer(for: DraggedItem.self) { ids in ids.map { DraggedItem(id: $0) } }
        .dragContainerSelection(Array(selection))
        .dropDestination(for: URL.self, isEnabled: !isFavorites) { urls, _ in
            Task { await model.add(urls, to: id) }
        }
        .toolbar {
            ToolbarItemGroup {
                Menu("Sort", systemImage: "arrow.up.arrow.down") { SortPickers() }
                Menu("Add", systemImage: "plus") {
                    Button("Photos and Videos…") { perform(.addPhotos) }
                    Button("Files and Folders…") { perform(.addFiles) }
                }
                .disabled(isFavorites || model.activity != nil)
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("New Folder…") { perform(.newFolder) }.disabled(isFavorites || model.tree.depth(of: id) >= Tree.levels)
                    Button("Refresh") { Task { await model.refresh() } }
                    ClearCacheButton(model: model)
                    Section("Storage: \(model.tree.usage.bytes.formatted(.byteCount(style: .file))) in \(model.tree.usage.files) files") {
                        Button("Export Everything…") { perform(.exportEverything) }
                    }
                }
                Button("Lock", systemImage: "lock") { model.lock() }
            }
            ToolbarSpacer(.fixed)
            // One label, so the other buttons stay where they are.
            ToolbarItem { Toggle("Select", isOn: Binding(get: { isSelecting }, set: { if $0 { isSelecting = true } else { endSelection() } })) }
        }
        .onChange(of: state.path) { endSelection() }
        .onChange(of: state.request) {
            // Folders further down the path may still be there and hear it too.
            guard let request = state.request, state.route == route else { return }
            state.request = nil
            perform(request)
        }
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

    private func keepSelection(of ids: Set<String>, isNewPlace: Bool) {
        let had = !selection.isEmpty
        selection.formIntersection(ids)
        if isNewPlace || (had && selection.isEmpty) { endSelection() }  // for example, all of them moved to another folder
    }

    private func perform(_ request: BrowserState.Request) {
        switch request {
        case .addPhotos: pickingPhotos = true
        case .addFiles: (pick, picking) = (.add, true)
        case .newFolder: (name, naming) = ("", .newFolder)
        case .exportEverything: export(model.tree.children(of: Tree.root).map(\.id))
        case .select: if isSelecting { endSelection() } else { isSelecting = true }
        case .find: finds += 1
        }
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
            .dropDestination(for: Dropped.self, isEnabled: item.isFolder) { dropped, _ in model.drop(dropped, on: item.id) }
            .contextMenu { menu(item) }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        if !item.isFolder { FavoriteButton(model: model, item: item) }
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
        if item.isFolder { state.path.append(.folder(item.id)) } else { Task { await model.show(item) } }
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
