import Foundation

/// A sort order of the object table.
public struct ListingSortOrder: Hashable, Sendable {
    public var column: ListingSortColumn
    public var ascending: Bool

    public init(column: ListingSortColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    /// The folder listing's default.
    public static let nameAscending = ListingSortOrder(column: .name, ascending: true)
    /// The All Files default: the most recently modified object first.
    public static let newestFirst = ListingSortOrder(column: .modified, ascending: false)
}

/// One sort order per listing scope, so All Files keeps "newest first" (or whatever the user picked there) while the
/// folder listing (and Versions, which lists a folder too) keeps its own.
public struct ListingSortMemory: Hashable, Sendable {
    private var folder = ListingSortOrder.nameAscending
    private var subtree = ListingSortOrder.newestFirst

    public init() {}

    public func order(for scope: ListingScope) -> ListingSortOrder {
        switch scope {
        case .folder: folder
        case .subtree: subtree
        }
    }

    public mutating func remember(_ order: ListingSortOrder, for scope: ListingScope) {
        switch scope {
        case .folder: folder = order
        case .subtree: subtree = order
        }
    }
}

/// Pages a listing requests by itself after its first page.
public enum ListingAutoLoad: Hashable, Sendable {
    /// Only what the user asks for: scrolling, Load More, Load All.
    case none
    /// Every page until the listing is complete or holds `objectLimit` objects. All Files needs every key, because the
    /// server lists in key order and the view is sorted by date.
    case untilComplete(objectLimit: Int)
    /// Pages until `key` is listed, at most `pageLimit` pages (Show in Enclosing Folder).
    case untilListed(key: String, pageLimit: Int)

    /// All Files stops by itself after this many objects (about 50 MB of rows); Load All continues.
    public static let allFilesObjectLimit = 100_000
    /// The same bound as revealing a column's highlighted folder: a 20,000-key folder.
    public static let revealPageLimit = 20

    public static let allFiles = ListingAutoLoad.untilComplete(objectLimit: allFilesObjectLimit)

    public static func reveal(_ key: String) -> ListingAutoLoad {
        .untilListed(key: key, pageLimit: revealPageLimit)
    }

    /// The key to select once the listing stops, if any.
    public var revealKey: String? {
        if case let .untilListed(key, _) = self { return key }
        return nil
    }

    /// Whether to request another page now.
    /// - Parameters:
    ///   - hasMore: the listing has a next page.
    ///   - objectCount: objects listed so far.
    ///   - pagesLoaded: pages listed so far, including the first.
    ///   - keyListed: the reveal key is among the listed objects.
    public func wantsAnotherPage(hasMore: Bool, objectCount: Int, pagesLoaded: Int, keyListed: Bool) -> Bool {
        guard hasMore else { return false }
        switch self {
        case .none:
            return false
        case let .untilComplete(objectLimit):
            return objectCount < objectLimit
        case let .untilListed(_, pageLimit):
            return !keyListed && pagesLoaded < pageLimit
        }
    }
}

/// What a merge of new rows into the sorted rows does once it is back from running off the main actor, where another
/// merge or a re-sort may have written the rows meanwhile.
public enum ListingMergeOutcome: Hashable, Sendable {
    /// The rows are what the merge started from: show its result.
    case apply
    /// Another merge wrote the rows: merge the same new rows again into the newer rows.
    case mergeAgain
    /// A re-sort rebuilt the rows, or is rebuilding them, from everything listed, which includes the new rows.
    case drop

    /// - Parameters:
    ///   - rowsUnchanged: the rows are still the ones the merge started from.
    ///   - rebuiltSince: a re-sort rebuilt the rows after the merge started.
    ///   - sorting: a re-sort is waiting or running.
    public static func decide(rowsUnchanged: Bool, rebuiltSince: Bool, sorting: Bool) -> ListingMergeOutcome {
        if sorting || rebuiltSince { return .drop }
        return rowsUnchanged ? .apply : .mergeAgain
    }
}
