import Foundation
import Testing

@testable import Core

private func item(
    _ id: String, _ name: String, in parent: String = Tree.root, folder: Bool = false, trashed: Bool = false, size: Int64 = 1, added: Double = 0,
    length: Double? = nil
) -> Item {
    Item(
        id: id, name: name, parent: parent, isFolder: folder, size: size, pieceSize: 1, added: Date(timeIntervalSinceReferenceDate: added),
        trashed: trashed ? .now : nil, info: MediaInfo(duration: length))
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
        #expect(nested.moveTargets(for: ["a"]).isEmpty, "it holds a folder, so C would get a third level")
        #expect(nested.moveTargets(for: ["c"]).map(\.path) == ["A"], "not into itself, the trash, where it already is, or a second level")
        #expect(nested.moveTargets(for: ["b"]).map(\.path) == ["Vault", "C"])
        #expect(nested.moveTargets(for: ["1"]).map(\.path) == ["Vault", "A / B", "C"])
        #expect(nested.moveTargets(for: ["1", "c"]).map(\.path) == ["Vault", "A"])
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

    // MARK: Sort

    private let mixed = Tree([
        item("f1", "Beta", folder: true, size: 9, added: 1, length: 9), item("f2", "alpha", folder: true, size: 0, added: 2),
        item("1", "b10", size: 30, added: 5, length: 60), item("2", "b9", size: 20, added: 6), item("3", "a", size: 30, added: 4, length: 7),
        item("4", "c", size: 10, added: 6, length: 60), item("5", "d", size: 5, added: 3, length: .nan),
    ])

    /// Folders first, a missing length last, and ties by name from A to Z, each in both directions.
    @Test(
        arguments: [
            (.name, false, ["alpha", "Beta", "a", "b9", "b10", "c", "d"]),
            (.name, true, ["Beta", "alpha", "d", "c", "b10", "b9", "a"]),
            (.added, false, ["Beta", "alpha", "d", "a", "b10", "b9", "c"]),
            (.added, true, ["alpha", "Beta", "b9", "c", "b10", "a", "d"]),
            (.size, false, ["alpha", "Beta", "d", "c", "b9", "a", "b10"]),
            (.size, true, ["alpha", "Beta", "a", "b10", "b9", "c", "d"]),
            (.length, false, ["alpha", "Beta", "a", "b10", "c", "b9", "d"]),
            (.length, true, ["alpha", "Beta", "b10", "c", "a", "b9", "d"]),
        ] as [(SortKey, Bool, [String])])
    func sorts(key: SortKey, descending: Bool, expected: [String]) {
        #expect(mixed.children(of: Tree.root, by: key, descending: descending).map(\.name) == expected)
    }

    @Test(arguments: SortKey.allCases, [false, true])
    func equalItemsKeepTheirOrder(key: SortKey, descending: Bool) {
        let tree = Tree(["3", "1", "2"].map { item($0, "same") })
        #expect(tree.children(of: Tree.root, by: key, descending: descending).map(\.id) == ["1", "2", "3"])
    }

    @Test func sortsByNameUnlessAsked() {
        #expect(mixed.children(of: Tree.root).map(\.name) == ["alpha", "Beta", "a", "b9", "b10", "c", "d"])
    }

    // MARK: Search

    private let library = Tree([
        item("t", "Travel", folder: true), item("j", "Café Japan", in: "t", folder: true), item("1", "CAFÉ.mp4", in: "j", size: 1),
        item("2", "cafe.jpg", size: 3), item("3", "Cafe\u{301} noir.mp4", in: "t", size: 2), item("4", "café.txt", trashed: true),
        item("x", "Old", folder: true, trashed: true), item("y", "Cafes", in: "x", folder: true), item("5", "cafe.mov", in: "y"),
        item("6", "cafe lost", in: "missing", size: 4),
    ])

    @Test(arguments: ["cafe", "CAFÉ", "cafe\u{301}", " café "])
    func searchIgnoresCaseAndAccentsAndTheTrash(text: String) {
        let found = library.search(text, by: .size, descending: false)
        #expect(found.map(\.item.id) == ["j", "1", "3", "2", "6"])
        #expect(found.map(\.path) == ["Travel", "Travel / Café Japan", "Travel", "Vault", "Vault"])
        #expect(library.search(text, by: .size, descending: true).map(\.item.id) == ["j", "6", "2", "3", "1"])
    }

    @Test(arguments: ["", " ", "\n\t", "nothing", "Old", "Travel / "])
    func searchFindsNothing(text: String) {
        #expect(library.search(text, by: .name, descending: false).isEmpty)
    }

    /// One of the two can also be in the trash. The other one is then still on screen at the top.
    @Test(arguments: [(false, ["a", "b", "1", "2"], ["Vault", "Vault", "A x", "B x"]), (true, ["a", "1"], ["Vault", "A x"])])
    func searchFindsFoldersMovedIntoEachOther(trashed: Bool, ids: [String], paths: [String]) {
        let tree = Tree([
            item("a", "A x", in: "b", folder: true), item("b", "B x", in: "a", folder: true, trashed: trashed), item("1", "x 1", in: "a"),
            item("2", "x 2", in: "b"),
        ])
        let found = tree.search("x", by: .name, descending: false)
        #expect(found.map(\.item.id) == ids && found.map(\.path) == paths)
    }

    // MARK: Continue watching

    private func position(_ seconds: Double, of duration: Double = 1000, saved: Double = 0) -> Position {
        Position(seconds: seconds, duration: duration, saved: Date(timeIntervalSinceReferenceDate: saved))
    }

    @Test func favoritesAreFilesThatAreNotInTheTrashLatestFirst() {
        func liked(_ item: Item, at seconds: Double) -> Item {
            var item = item
            item.favorited = Date(timeIntervalSinceReferenceDate: seconds)
            return item
        }
        let tree = Tree([
            liked(item("early", "a"), at: 1), liked(item("late", "b", in: "folder"), at: 3), liked(item("same", "c"), at: 1), item("plain", "d"),
            liked(item("gone", "e", trashed: true), at: 4), liked(item("inside", "f", in: "old"), at: 5), liked(item("folder", "g", folder: true), at: 6),
            item("old", "old", folder: true, trashed: true),
        ])
        #expect(tree.favorites.map(\.id) == ["late", "early", "same"])
        #expect(tree.favorites(by: .name, descending: true).map(\.id) == ["same", "late", "early"])
    }

    @Test func continueWatchingLeavesOutWhatCannotContinue() {
        let tree = Tree(
            ["early", "start", "nearEnd", "finished", "short", "minute", "unknown"].map { item($0, $0) } + [
                item("trashed", "a", trashed: true), item("old", "old", folder: true, trashed: true), item("sub", "sub", in: "old", folder: true),
                item("inside", "b", in: "sub"), item("lost", "c", in: "missing"),
            ])
        let found = tree.continueWatching([
            "early": position(9.9, saved: 1), "start": position(10, saved: 2), "nearEnd": position(949, saved: 3), "finished": position(950, saved: 4),
            "short": position(30, of: 59, saved: 5), "minute": position(30, of: 60, saved: 6), "unknown": position(200, of: .nan, saved: 7),
            "trashed": position(200, saved: 8), "inside": position(200, saved: 9), "lost": position(200, saved: 10), "deleted": position(200, saved: 11),
        ])
        #expect(found.map(\.item.id) == ["lost", "minute", "nearEnd", "start"])
        #expect(found.map(\.left) == [800, 30, 51, 990])
    }

    @Test(arguments: [(0, 0), (9, 9), (10, 10), (11, 10)])
    func continueWatchingShowsTheTenMostRecent(count: Int, expected: Int) {
        let ids = (0..<count).map { "v\($0)" }
        let positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, position(200, saved: Double($0))) })
        #expect(Tree(ids.map { item($0, $0) }).continueWatching(positions).map(\.item.id) == Array(ids.reversed().prefix(expected)))
    }

    @Test func continueWatchingKeepsItsOrderForEqualTimes() {
        let tree = Tree(["3", "1", "2"].map { item($0, "same") })
        #expect(tree.continueWatching(["1": position(20), "2": position(20), "3": position(20)]).map(\.item.id) == ["1", "2", "3"])
    }
}
