import QuickLook
import SwiftUI

struct BrowserView: View {
    @Bindable var model: VaultModel
    /// The IDs of the open folders.
    @State private var path: [String] = []
    /// Whether the first screen shows search results.
    @State private var isSearching = false

    var body: some View {
        NavigationStack(path: $path) {
            folder(Tree.root)
                .navigationDestination(for: String.self) { folder($0) }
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
    }

    private func folder(_ id: String) -> some View {
        FolderGrid(
            model: model, folder: id, hint: id == Tree.root ? Text("Add files on your Mac") : nil,
            listed: { _, isNewPlace in if id == Tree.root, isNewPlace { isSearching.toggle() } }, cell: cell
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if id == Tree.root, !isSearching, !model.continueWatching.isEmpty { ContinueWatching(model: model) }
        }
        .toolbar {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Refresh") { Task { await model.refresh() } }
                ClearCacheButton(model: model)
                Text("Storage: \(model.tree.usage.bytes.formatted(.byteCount(style: .file))) in \(model.tree.usage.files) files")
            }
            Button("Lock", systemImage: "lock") { model.lock() }
        }
    }

    @ViewBuilder private func cell(_ item: Item, _ folderPath: String?) -> some View {
        // Folders, photos and recordings open while something else opens. Other files wait, because both use the same progress line.
        let button = Button {
            if item.isFolder { path.append(item.id) } else { Task { await model.show(item) } }
        } label: {
            ItemCell(model: model, item: item, path: folderPath)
        }
        .buttonStyle(.plain)
        .disabled(model.activity != nil && item.media == nil && !item.isFolder)
        if item.media == .video {
            button.contextMenu {
                details(item)
            } preview: {
                VideoPreview(model: model, item: item)
                    .aspectRatio(CGFloat(item.info?.width ?? 16) / CGFloat(max(item.info?.height ?? 9, 1)), contentMode: .fit)
                    .frame(width: 320)
            }
        } else {
            button.contextMenu { details(item) }
        }
    }

    private func details(_ item: Item) -> some View {
        Button("Details") { model.details = item }
    }
}

/// Partly watched videos and recordings, most recent first.
private struct ContinueWatching: View {
    let model: VaultModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Continue watching").font(.headline).accessibilityAddTraits(.isHeader).padding(.horizontal)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(model.continueWatching, id: \.item.id) { entry in
                        Button {
                            Task { await model.show(entry.item) }
                        } label: {
                            cell(entry.item, left: entry.left)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func cell(_ item: Item, left: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear
                .frame(height: 68)
                .overlay {
                    if let data = model.thumbnails[item.id] {
                        DataImage(data: data).scaledToFill()
                    } else {
                        Image(systemName: item.media == .audio ? "waveform" : "film").font(.title).foregroundStyle(.secondary)
                    }
                }
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityHidden(true)
            Text(item.name).font(.caption).lineLimit(1)
            Text(leftText(left)).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: 120)
        .contentShape(.rect)
        .task { await model.wantThumbnail(item) }
    }

    private func leftText(_ seconds: Double) -> String { seconds < 60 ? "Less than 1 min left" : "\(Int(seconds / 60)) min left" }
}
