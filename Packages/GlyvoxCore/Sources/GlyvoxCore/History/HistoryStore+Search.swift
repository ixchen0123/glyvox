import Foundation
import GRDB
import Synchronization

/// `TextSearch` inside SQLite, so that a search filters before it pages and never reads every text
/// into the app. Each connection registers these when it opens; the database file holds nothing of them.
enum SearchFunctions {
    /// `textMatches(text, query)`: whether the text contains the query. An empty query matches everything.
    static let matches = function("textMatches") { $0.matches($1) }
    /// `textIs(text, query)`: whether the text is the query.
    static let isAll = function("textIs") { $0.isAll(of: $1) }

    static func register(in db: Database) {
        db.add(function: matches)
        db.add(function: isAll)
    }

    private static func function(_ name: String, _ compare: @escaping @Sendable (TextSearch, String) -> Bool) -> DatabaseFunction {
        // One statement asks about one query, row after row.
        let last = Mutex<(query: String, search: TextSearch?)>(("", nil))
        return DatabaseFunction(name, argumentCount: 2, pure: true) { values in
            guard let text = String.fromDatabaseValue(values[0]), let query = String.fromDatabaseValue(values[1]) else { return false }
            let search = last.withLock { last in
                if last.query != query { last = (query, TextSearch(query)) }
                return last.search
            }
            return search.map { compare($0, text) } ?? true
        }
    }
}
