import CcinnBucketKit
import Foundation
import StorageKit
import Testing

@Suite("All Files: subtree listing, sort memory and auto-load")
struct AllFilesTests {
    private static func entry(_ key: String, size: Int64 = 1, modified: TimeInterval? = nil) -> ObjectEntry {
        ObjectEntry(key: key, size: size, lastModified: modified.map(Date.init(timeIntervalSince1970:)))
    }

    private static func page(_ objects: [ObjectEntry], folders: [String] = [], next: String? = nil) -> ListPage {
        ListPage(objects: objects, commonPrefixes: folders, isTruncated: next != nil, nextToken: next.map { .continuation($0) }, apiVersion: .v2)
    }

    // MARK: 1.1 Scope

    @Test("scope decides the delimiter: folders use `/`, subtrees none")
    func delimiter() {
        #expect(ListingScope.folder.delimiter == "/")
        #expect(ListingScope.subtree.delimiter == nil)
        #expect(ListingAccumulator(prefix: "logs/").scope == .folder, "the folder scope stays the default")
    }

    @Test("subtree: nested objects become rows named by their relative path; markers at any depth and common prefixes are skipped")
    func subtreeRows() {
        var listing = ListingAccumulator(prefix: "logs/", scope: .subtree)
        listing.append(Self.page([
            Self.entry("logs/", size: 0),
            Self.entry("logs/api/", size: 0),
            Self.entry("logs/api/2024-06-01.gz", size: 10),
            Self.entry("logs/api/deep/x/", size: 0),
            Self.entry("logs/api/deep/x/y.json", size: 5),
        ], folders: ["logs/ignored/"], next: "t"))
        #expect(!listing.isComplete)
        #expect(listing.nextToken == .continuation("t"))
        listing.append(Self.page([Self.entry("logs/top.txt", size: 7), Self.entry("logs/web//odd.log", size: 3)]))
        #expect(listing.isComplete)
        #expect(listing.folderCount == 0)
        #expect(listing.rows.allSatisfy { $0.kind == .object })
        #expect(listing.rows.map(\.name) == ["api/2024-06-01.gz", "api/deep/x/y.json", "top.txt", "web//odd.log"])
        #expect(listing.rows.map(\.key) == ["logs/api/2024-06-01.gz", "logs/api/deep/x/y.json", "logs/top.txt", "logs/web//odd.log"])
        #expect(listing.objectCount == 4)
        #expect(listing.totalBytes == 25)
    }

    @Test("subtree: a non-empty key ending in `/` is an object, not a marker")
    func subtreeKeepsNonEmptySlashKeys() {
        var listing = ListingAccumulator(prefix: "", scope: .subtree)
        listing.append(Self.page([Self.entry("data/", size: 12), Self.entry("data/a", size: 1)]))
        #expect(listing.rows.map(\.key) == ["data/", "data/a"])
        #expect(listing.totalBytes == 13)
    }

    @Test("folder scope is unchanged: direct-child markers and prefixes are folders")
    func folderScopeUnchanged() {
        var listing = ListingAccumulator(prefix: "logs/", scope: .folder)
        listing.append(Self.page([Self.entry("logs/", size: 0), Self.entry("logs/web/", size: 0), Self.entry("logs/a.txt", size: 2)],
                                 folders: ["logs/api/"]))
        #expect(listing.rows.map(\.name) == ["api", "web", "a.txt"])
        #expect(listing.folderCount == 2)
        #expect(listing.objectCount == 1)
    }

    @Test("newest first puts the most recent file of any depth on top; undated files sink to the end")
    func newestFirst() {
        var listing = ListingAccumulator(prefix: "logs/", scope: .subtree)
        listing.append(Self.page([
            Self.entry("logs/a/old.gz", modified: 100),
            Self.entry("logs/b/c/newest.gz", modified: 300),
            Self.entry("logs/undated.gz"),
            Self.entry("logs/mid.gz", modified: 200),
        ]))
        let order = ListingSortOrder.newestFirst
        let sorted = ListingSorter.sorted(listing.rows, by: order.column, ascending: order.ascending)
        #expect(sorted.map(\.name) == ["b/c/newest.gz", "mid.gz", "a/old.gz", "undated.gz"])
    }

    // MARK: 1.2 Sort memory

    @Test("sort memory: folders default to name ascending, subtrees to newest first, each remembered on its own")
    func sortMemory() {
        var memory = ListingSortMemory()
        #expect(memory.order(for: .folder) == ListingSortOrder(column: .name, ascending: true))
        #expect(memory.order(for: .subtree) == ListingSortOrder(column: .modified, ascending: false))
        #expect(ListingSortOrder.nameAscending == memory.order(for: .folder))
        #expect(ListingSortOrder.newestFirst == memory.order(for: .subtree))

        memory.remember(ListingSortOrder(column: .size, ascending: false), for: .subtree)
        #expect(memory.order(for: .subtree) == ListingSortOrder(column: .size, ascending: false))
        #expect(memory.order(for: .folder) == .nameAscending, "changing the subtree order leaves the folder order alone")

        memory.remember(ListingSortOrder(column: .kind, ascending: true), for: .folder)
        #expect(memory.order(for: .folder) == ListingSortOrder(column: .kind, ascending: true))
        #expect(memory.order(for: .subtree) == ListingSortOrder(column: .size, ascending: false))
    }

    // MARK: 1.3 Auto-load

    @Test("auto-load none: only what the user asks for")
    func autoLoadNone() {
        #expect(!ListingAutoLoad.none.wantsAnotherPage(hasMore: true, objectCount: 0, pagesLoaded: 1, keyListed: false))
    }

    @Test("auto-load until complete: continues below the object limit while more pages exist")
    func autoLoadUntilComplete() {
        let policy = ListingAutoLoad.untilComplete(objectLimit: 2_000)
        #expect(policy.wantsAnotherPage(hasMore: true, objectCount: 1_000, pagesLoaded: 1, keyListed: false))
        #expect(policy.wantsAnotherPage(hasMore: true, objectCount: 1_999, pagesLoaded: 50, keyListed: false))
        #expect(!policy.wantsAnotherPage(hasMore: true, objectCount: 2_000, pagesLoaded: 2, keyListed: false), "stops at the limit")
        #expect(!policy.wantsAnotherPage(hasMore: true, objectCount: 2_500, pagesLoaded: 3, keyListed: false))
        #expect(!policy.wantsAnotherPage(hasMore: false, objectCount: 10, pagesLoaded: 1, keyListed: false), "stops when complete")
        #expect(ListingAutoLoad.allFiles == .untilComplete(objectLimit: ListingAutoLoad.allFilesObjectLimit))
        #expect(ListingAutoLoad.allFilesObjectLimit == 100_000)
    }

    @Test("auto-load until listed: continues until the key appears, at most the page limit")
    func autoLoadUntilListed() {
        let policy = ListingAutoLoad.untilListed(key: "logs/a.gz", pageLimit: 3)
        #expect(policy.wantsAnotherPage(hasMore: true, objectCount: 1_000, pagesLoaded: 1, keyListed: false))
        #expect(policy.wantsAnotherPage(hasMore: true, objectCount: 2_000, pagesLoaded: 2, keyListed: false))
        #expect(!policy.wantsAnotherPage(hasMore: true, objectCount: 3_000, pagesLoaded: 3, keyListed: false), "page limit")
        #expect(!policy.wantsAnotherPage(hasMore: true, objectCount: 1_000, pagesLoaded: 1, keyListed: true), "found")
        #expect(!policy.wantsAnotherPage(hasMore: false, objectCount: 10, pagesLoaded: 1, keyListed: false), "complete")
        #expect(policy.revealKey == "logs/a.gz")
        #expect(ListingAutoLoad.none.revealKey == nil)
        #expect(ListingAutoLoad.allFiles.revealKey == nil)
        #expect(ListingAutoLoad.reveal("k") == .untilListed(key: "k", pageLimit: ListingAutoLoad.revealPageLimit))
    }


    // MARK: 1.7 Merges off the main actor

    @Test("merge outcome: apply onto unchanged rows, merge again after another merge, drop after or during a re-sort")
    func mergeOutcome() {
        #expect(ListingMergeOutcome.decide(rowsUnchanged: true, rebuiltSince: false, sorting: false) == .apply)
        #expect(ListingMergeOutcome.decide(rowsUnchanged: false, rebuiltSince: false, sorting: false) == .mergeAgain,
                "another merge wrote rows: these rows are not in them yet")
        #expect(ListingMergeOutcome.decide(rowsUnchanged: false, rebuiltSince: true, sorting: false) == .drop,
                "a re-sort rebuilt rows from everything listed, these rows included")
        #expect(ListingMergeOutcome.decide(rowsUnchanged: true, rebuiltSince: false, sorting: true) == .drop,
                "a re-sort started during the merge rebuilds from everything listed")
        #expect(ListingMergeOutcome.decide(rowsUnchanged: false, rebuiltSince: true, sorting: true) == .drop)
    }
}
