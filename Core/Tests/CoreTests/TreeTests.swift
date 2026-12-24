import Foundation
import Testing

@testable import Core

private func item(_ id: String, _ name: String, in parent: String = Tree.root, folder: Bool = false, trashed: Bool = false) -> Item {
    Item(id: id, name: name, parent: parent, isFolder: folder, size: 1, pieceSize: 1, added: .distantPast, trashed: trashed ? .now : nil)
}

@Suite struct TreeTests {
    @Test func listsFoldersFirstAndHidesTrash() {
        let tree = Tree([item("1", "b10.txt"), item("2", "b9.txt"), item("3", "zoo", folder: true), item("4", "gone", trashed: true)])
        #expect(tree.children(of: Tree.root).map(\.name) == ["zoo", "b9.txt", "b10.txt"])
        #expect(tree.trash.map(\.id) == ["4"])
    }

    /// Another device can delete a folder forever while this one uploads into it. The file must stay reachable.
    @Test func showsItemsWithAMissingFolderAtTheTop() {
        let tree = Tree([item("1", "lost.txt", in: "deleted-folder")])
        #expect(tree.children(of: Tree.root).map(\.id) == ["1"])
    }

    @Test func findsEverythingInsideAFolderIncludingTrashedItems() {
        let tree = Tree([item("a", "a", folder: true), item("b", "b", in: "a", folder: true), item("c", "c", in: "b", trashed: true), item("d", "d")])
        #expect(Set(tree.subtree(of: "a")) == ["a", "b", "c"])
        #expect(tree.subtree(of: "a").last == "a", "a folder goes after its contents, so an interrupted delete strands nothing")
    }

    @Test(arguments: [("a.txt", "a 2.txt"), ("A.TXT", "A 2.TXT"), ("new.txt", "new.txt"), ("noext", "noext 2"), (".env", ".env 2")])
    func avoidsNamesAlreadyInTheFolder(wanted: String, expected: String) {
        let tree = Tree([item("1", "a.txt"), item("2", "noext"), item("3", ".env"), item("4", "new.txt", trashed: true)])
        #expect(tree.freeName(wanted, in: Tree.root) == expected)
    }

    @Test(arguments: [("a/b", "a-b"), ("a:b", "a-b"), ("..", "_"), (".", "_"), ("", "_"), ("../../x", "..-..-x"), ("ok.txt", "ok.txt")])
    func namesCannotEscapeTheirFolder(name: String, expected: String) {
        #expect(safeFileName(name) == expected)
    }

    @Test func exportKeepsFoldersAndNeverOverwrites() {
        let tree = Tree([
            item("f", "docs", folder: true), item("1", "x.txt", in: "f"), item("2", "X.txt", in: "f"),
            item("t", "old", folder: true, trashed: true), item("3", "hidden", in: "t"),
        ])
        let plan = tree.exportPlan(tree.children(of: Tree.root).map(\.id))
        #expect(
            plan.map(\.path) == [["docs"], ["docs", "x.txt"], ["docs", "X 2.txt"]] || plan.map(\.path) == [["docs"], ["docs", "X.txt"], ["docs", "x 2.txt"]])
    }

    @Test func restoresToTheTopWhenTheFolderIsGoneOrTrashed() {
        let tree = Tree([
            item("t", "old", folder: true, trashed: true), item("1", "a", in: "t", trashed: true), item("2", "b", in: "missing", trashed: true),
            item("k", "keep", folder: true), item("3", "c", in: "k", trashed: true),
        ])
        #expect(tree.restoreParent(for: "1") == Tree.root)
        #expect(tree.restoreParent(for: "2") == Tree.root)
        #expect(tree.restoreParent(for: "3") == "k")
    }

    private let nested = Tree([
        item("a", "A", folder: true), item("b", "B", in: "a", folder: true), item("c", "C", folder: true),
        item("t", "T", folder: true, trashed: true), item("u", "U", in: "t", folder: true), item("1", "x.txt", in: "a"),
    ])

    @Test func movesOnlyToFoldersThatMakeSense() {
        #expect(nested.moveTargets(for: ["a"]).map(\.path) == ["C"], "not into itself, its own subfolder, the trash, or where it already is")
        #expect(nested.moveTargets(for: ["1"]).map(\.path) == ["Vault", "A / B", "C"])
        #expect(nested.moveTargets(for: ["1", "c"]).map(\.path) == ["Vault", "A", "A / B"])
    }

    /// Two devices can each move one folder into the other before they sync.
    @Test func foldersMovedIntoEachOtherStayReachable() {
        let tree = Tree([item("a", "A", in: "b", folder: true), item("b", "B", in: "a", folder: true), item("1", "x", in: "b")])
        #expect(tree.children(of: Tree.root).map(\.id) == ["a", "b"])
        #expect(tree.exportPlan(["a", "b"]).map(\.path) == [["A"], ["B"], ["B", "x"]])
        #expect(tree.subtree(of: "a") == ["a"], "deleting one forever must not take the other with it")
        #expect(tree.moveTargets(for: ["a"]).map(\.id) == [Tree.root])
    }

    @Test func storageCountsTheTrashToo() {
        let tree = Tree([item("1", "a"), item("2", "b", trashed: true), item("f", "f", folder: true)])
        #expect(tree.usage.files == 2 && tree.usage.bytes == 2)
    }
}
