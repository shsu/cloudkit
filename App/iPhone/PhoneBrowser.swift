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
        let items = model.tree.children(of: id)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 16) {
                ForEach(items) { item in
                    cell(item)
                }
            }
            .padding()
        }
        .overlay {
            if items.isEmpty, model.activity == nil {
                ContentUnavailableView("No Files", systemImage: "folder", description: id == Tree.root ? Text("Add files on your Mac") : nil)
            }
        }
        .navigationTitle(model.tree.items[id]?.name ?? "Vault")
        .refreshable { await model.refresh() }
        .toolbar {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Refresh") { Task { await model.refresh() } }
                Text("Storage: \(model.tree.usage.bytes.formatted(.byteCount(style: .file))) in \(model.tree.usage.files) files")
            }
            Button("Lock", systemImage: "lock") { model.lock() }
        }
    }

    @ViewBuilder private func cell(_ item: Item) -> some View {
        // Folders, photos and recordings open while something else opens. Other files wait, because both use the same progress line.
        let button = Button {
            if item.isFolder { path.append(item.id) } else { Task { await model.show(item) } }
        } label: {
            ItemCell(model: model, item: item)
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
