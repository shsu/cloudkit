import Observation
import SwiftUI

/// Where the browser is, and what the menu bar asks of the open folder. Gone while the vault is locked, which disables those menus.
@Observable final class BrowserState {
    nonisolated enum Route: Hashable {
        case folder(String)
        case favorites
        case trash
    }
    enum Request { case addPhotos, addFiles, newFolder, exportEverything, select, find }

    var path: [Route] = []
    /// The open folder does it and clears it.
    var request: Request?

    var route: Route { path.last ?? .folder(Tree.root) }
    var isFolder: Bool { if case .folder = route { true } else { false } }

    /// The place to highlight in the sidebar.
    var place: Route? {
        get { route }
        set { if let newValue { path = newValue == .folder(Tree.root) ? [] : [newValue] } }  // a click beside the rows changes nothing
    }
}

/// Everything in the toolbar and the player is also in the menu bar.
struct MacCommands: Commands {
    let model: VaultModel
    @FocusedValue(BrowserState.self) private var browser
    @FocusedValue(PlayerState.self) private var player

    /// The browser is on screen, and no player or photo covers it.
    private var isBrowsing: Bool { browser != nil && model.viewing == nil }
    private var isInFolder: Bool { isBrowsing && browser?.isFolder == true }
    private var hasRoomForFolder: Bool { if isInFolder, case .folder(let id) = browser?.route { model.tree.depth(of: id) < Tree.levels } else { false } }
    private var isInGrid: Bool { isBrowsing && browser?.route != .trash }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {  // one window only
            Button("New Folder…") { browser?.request = .newFolder }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!hasRoomForFolder)
            Divider()
            Button("Add Photos and Videos…") { browser?.request = .addPhotos }.disabled(!isInFolder || model.activity != nil)
            Button("Add Files and Folders…") { browser?.request = .addFiles }.keyboardShortcut("o").disabled(!isInFolder || model.activity != nil)
            Divider()
            Button("Export Everything…") { browser?.request = .exportEverything }.disabled(!isInFolder)
            ClearCacheButton(model: model).disabled(!isBrowsing)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Select") { browser?.request = .select }.disabled(!isInGrid)
            Button("Find…") { browser?.request = .find }.keyboardShortcut("f").disabled(!isInGrid)
        }
        SidebarCommands()
        CommandGroup(before: .sidebar) {
            Menu("Sort") { SortPickers() }.disabled(!isInGrid)
            Button("Refresh") { Task { await model.refresh() } }.keyboardShortcut("r").disabled(!isBrowsing)
            Divider()
        }
        CommandMenu("Go") {
            Button("Vault") { browser?.place = .folder(Tree.root) }.keyboardShortcut("1").disabled(!isBrowsing)
            Button("Favorites") { browser?.place = .favorites }.keyboardShortcut("2").disabled(!isBrowsing)
            Button("Recently Deleted") { browser?.place = .trash }.keyboardShortcut("3").disabled(!isBrowsing)
        }
        // The keys belong to the buttons of the player. Here, Space could get lost while someone types a search.
        CommandMenu("Playback") {
            Group {
                Button(player?.isPlaying == true ? "Pause" : "Play") { player?.playOrPause() }
                Button("Back 30 Seconds") { player?.skip(-30) }
                Button("Forward 30 Seconds") { player?.skip(30) }
                Button("Forward 60 Seconds") { player?.skip(60) }
                Picker("Speed", selection: Binding(get: { player?.speed ?? 1 }, set: { player?.setSpeed($0) })) {
                    ForEach(PlayerState.speeds, id: \.self) { Text("\($0.formatted())×") }
                }
                SubtitlePicker().disabled(model.viewing?.media != .audio)
            }
            .disabled(player == nil)
        }
    }
}
