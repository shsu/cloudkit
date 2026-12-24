import SwiftUI

struct RootView: View {
    @Bindable var model: VaultModel

    var body: some View {
        Group {
            switch model.phase {
            case .locked: LockView(model: model)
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

struct LockView: View {
    let model: VaultModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.largeTitle).accessibilityHidden(true)
            Text("Vault is locked").font(.title2)
            Button("Unlock") { Task { await model.unlock() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    }
}

/// A folder, or what a search across the vault found. Each app adds its own cells and buttons.
struct FolderGrid<Cell: View>: View {
    let model: VaultModel
    let folder: String
    /// The smallest width of a thumbnail.
    var minimum: CGFloat = 104
    /// Shown in an empty folder.
    var hint: Text?
    /// Rows above the grid. A search hides them.
    var rows: [ItemRow] = []
    /// Shows the favorites of the whole vault instead of the folder.
    var isFavorites = false
    /// Each change moves the cursor to the search field.
    var finds = 0
    /// Gets the IDs in the grid, and whether a search just began or ended.
    var listed: (_ ids: Set<String>, _ isNewPlace: Bool) -> Void = { _, _ in }
    /// Gets a folder path only for a search result.
    @ViewBuilder let cell: (_ item: Item, _ path: String?) -> Cell
    @State private var text = ""
    @State private var found: [(item: Item, path: String?)]?
    @FocusState private var isTyping: Bool
    @AppStorage("sortKey") private var key = SortKey.name
    @AppStorage("sortDescending") private var descending = false

    var body: some View {
        let listing = Listing(
            items: model.tree.items, text: text.trimmingCharacters(in: .whitespacesAndNewlines), key: key, descending: descending)
        ScrollView {
            if !listing.isSearch { ForEach(rows) { $0 } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12)], spacing: 16) {
                ForEach(found ?? [], id: \.item.id) { cell($0.item, $0.path) }
            }
            .padding()
        }
        .overlay {
            if let found, found.isEmpty {
                if listing.isSearch {
                    ContentUnavailableView.search(text: listing.text)
                } else if model.activity == nil {
                    ContentUnavailableView("No Files", systemImage: "folder", description: hint)
                }
            }
        }
        .navigationTitle(isFavorites ? "Favorites" : model.tree.items[folder]?.name ?? "Vault")
        .refreshable { await model.refresh() }
        .searchable(text: $text)
        .searchFocused($isTyping)
        .onChange(of: model.viewing) { isTyping = false }  // so the player gets the keys, and the phone's keyboard doesn't cover it
        .onChange(of: finds) { isTyping = true }
        .onChange(of: listing, initial: true) { old, new in
            let list: [(item: Item, path: String?)] =
                new.isSearch
                ? model.tree.search(new.text, by: new.key, descending: new.descending).map { ($0.item, $0.path) }
                : (isFavorites
                    ? model.tree.favorites(by: new.key, descending: new.descending)
                    : model.tree.children(of: folder, by: new.key, descending: new.descending)).map { ($0, nil) }
            found = list
            listed(Set(list.map(\.item.id)), old.isSearch != new.isSearch)
        }
    }
}

/// What the grid's contents depend on. They are worked out again only when this changes, because the screen redraws far more often.
private nonisolated struct Listing: Equatable {
    let items: [String: Item]
    let text: String
    let key: SortKey
    let descending: Bool
    var isSearch: Bool { !text.isEmpty }
}

extension SortKey {
    fileprivate var title: String {
        switch self {
        case .name: "Name"
        case .added: "Date Added"
        case .size: "Size"
        case .length: "Length"
        }
    }
}

struct ClearCacheButton: View {
    let model: VaultModel

    var body: some View {
        Button("Clear Cache (\(model.cacheBytes.formatted(.byteCount(style: .file))))") { model.clearCache() }
            .disabled(model.cacheBytes == 0)
    }
}

/// The contents of a Sort menu.
struct SortPickers: View {
    @AppStorage("sortKey") private var key = SortKey.name
    @AppStorage("sortDescending") private var descending = false

    var body: some View {
        Group {
            Picker("Sort By", selection: $key) { ForEach(SortKey.allCases, id: \.self) { Text($0.title) } }
            Picker("Direction", selection: $descending) {
                Text("Ascending").tag(false)
                Text("Descending").tag(true)
            }
        }
        .pickerStyle(.inline)
    }
}

struct FavoriteButton: View {
    let model: VaultModel
    let item: Item

    var body: some View {
        let isFavorite = model.isFavorite(item)
        Button(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "heart.fill" : "heart") {
            Task { await model.toggleFavorite(item) }
        }
    }
}

/// A line of files to open with one click, such as the favorites. An empty one takes no space.
struct ItemRow: View, Identifiable {
    let model: VaultModel
    let title: String
    /// The caption is the second line, such as the time left.
    let entries: [(item: Item, caption: String?)]
    nonisolated var id: String { title }

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader).padding(.horizontal)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(entries, id: \.item.id) { entry in
                            Button {
                                Task { await model.show(entry.item) }
                            } label: {
                                cell(entry.item, entry.caption)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { FavoriteButton(model: model, item: entry.item) }
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.top, 8)
        }
    }

    private func cell(_ item: Item, _ caption: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear
                .frame(height: 68)
                .overlay {
                    if let data = model.thumbnails[item.id] {
                        DataImage(data: data).scaledToFill()
                    } else {
                        Image(systemName: item.symbol).font(.title).foregroundStyle(.secondary)
                    }
                }
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityHidden(true)
            Text(item.name).font(.caption).lineLimit(1)
            if let caption { Text(caption).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(width: 120)
        .contentShape(.rect)
        .task { await model.wantThumbnail(item) }
    }
}

extension ItemRow {
    static func favorites(_ model: VaultModel) -> ItemRow { ItemRow(model: model, title: "Favorites", entries: model.tree.favorites.map { ($0, nil) }) }
}

extension Item {
    /// Stands in for a missing thumbnail.
    fileprivate var symbol: String {
        if isFolder { return "folder.fill" }
        return switch media {
        case .photo: "photo"
        case .video: "film"
        case .audio: "waveform"
        case nil: "doc"
        }
    }
}

struct ItemCell: View {
    let model: VaultModel
    let item: Item
    /// The folder of a search result.
    var path: String?
    var isSelected = false
    var isPreviewing = false

    var body: some View {
        VStack(spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data = model.thumbnails[item.id] {
                        DataImage(data: data).scaledToFill()
                    } else {
                        Image(systemName: item.symbol).font(.largeTitle).foregroundStyle(.secondary)
                    }
                }
                .overlay { if item.media == .video { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 4) } }
                .overlay { if isPreviewing, model.viewing == nil { VideoPreview(model: model, item: item) } }
                .overlay(alignment: .bottomTrailing) {
                    if let seconds = item.info?.duration {
                        Text(lengthText(seconds)).font(.caption2).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 2).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).padding(4)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if model.isFavorite(item) { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 3).padding(6) }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected { Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white, .tint).padding(4) }
                }
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 8))
            Text(item.name).font(.caption).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            if let path { Text(path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path.map { "\(item.name), in \($0)" } ?? item.name)
        .accessibilityValue([item.info?.duration.map(lengthText), model.isFavorite(item) ? "Favorite" : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task { await model.wantThumbnail(item) }
    }
}

struct DataImage: View {
    let data: Data

    var body: some View {
        #if os(iOS)
            if let image = UIImage(data: data) { Image(uiImage: image).resizable() }
        #else
            if let image = NSImage(data: data) { Image(nsImage: image).resizable() }
        #endif
    }
}
