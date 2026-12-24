import QuickLook
import SwiftUI

struct BrowserView: View {
    @Bindable var model: VaultModel
    /// The IDs of the open folders.
    @State private var path: [String] = []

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
            rows: id == Tree.root ? [.favorites(model), continueWatching] : [], cell: cell
        )
        .toolbar {
            ToolbarItem {
                Menu("More", systemImage: "ellipsis.circle") {
                    Menu("Sort") { SortPickers() }
                    Button("Refresh") { Task { await model.refresh() } }
                    ClearCacheButton(model: model)
                    Text("Storage: \(model.tree.usage.bytes.formatted(.byteCount(style: .file))) in \(model.tree.usage.files) files")
                }
            }
            ToolbarItem(placement: .topBarPinnedTrailing) { Button("Lock", systemImage: "lock") { model.lock() } }
        }
    }

    private var continueWatching: ItemRow {
        ItemRow(model: model, title: "Continue watching", entries: model.continueWatching.map { ($0.item, leftText($0.left)) })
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
                menu(item)
            } preview: {
                VideoPreview(model: model, item: item)
                    .aspectRatio(CGFloat(item.info?.width ?? 16) / CGFloat(max(item.info?.height ?? 9, 1)), contentMode: .fit)
                    .frame(width: 320)
            }
        } else {
            button.contextMenu { menu(item) }
        }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        if !item.isFolder { FavoriteButton(model: model, item: item) }
        Button("Details") { model.details = item }
    }
}
