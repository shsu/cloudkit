import SwiftUI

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
    /// Shown in an empty folder.
    var hint: Text?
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 16) {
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
        .navigationTitle(model.tree.items[folder]?.name ?? "Vault")
        .refreshable { await model.refresh() }
        .searchable(text: $text)
        .searchFocused($isTyping)
        .onChange(of: model.viewing) { isTyping = false }  // so the player gets the keys, and the phone's keyboard doesn't cover it
        .toolbar {
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker("Sort By", selection: $key) { ForEach(SortKey.allCases, id: \.self) { Text($0.title) } }
                Picker("Direction", selection: $descending) {
                    Text("Ascending").tag(false)
                    Text("Descending").tag(true)
                }
            }
            .pickerStyle(.inline)
        }
        .onChange(of: listing, initial: true) { old, new in
            let list: [(item: Item, path: String?)] =
                new.isSearch
                ? model.tree.search(new.text, by: new.key, descending: new.descending).map { ($0.item, $0.path) }
                : model.tree.children(of: folder, by: new.key, descending: new.descending).map { ($0, nil) }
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

struct ItemCell: View {
    let model: VaultModel
    let item: Item
    /// The folder of a search result.
    var path: String?
    var isSelected = false
    var isPreviewing = false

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
                .overlay { if isPreviewing, model.viewing == nil { VideoPreview(model: model, item: item) } }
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
            if let path { Text(path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path.map { "\(item.name), in \($0)" } ?? item.name)
        .accessibilityValue(item.info?.duration.map(lengthText) ?? "")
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
