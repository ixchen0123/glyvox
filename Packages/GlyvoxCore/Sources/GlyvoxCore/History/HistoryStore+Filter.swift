import Foundation
import GRDB

/// Which dictations a listing, search or export covers. Nothing set means all.
public struct DictationFilter: Sendable, Equatable {
    /// Words in the dictated or raw text, compared as `TextSearch` does.
    public var query: String
    /// An app's name or bundle ID, ignoring case, accents and width.
    public var app: String?
    public var since: Date?
    /// Entries before this date.
    public var until: Date?
    public var withAudio: Bool

    public init(query: String = "", app: String? = nil, since: Date? = nil, until: Date? = nil, withAudio: Bool = false) {
        self.query = query; self.app = app; self.since = since; self.until = until; self.withAudio = withAudio
    }
}

public struct DictationPage: Sendable, Equatable {
    /// Every match, not only this page.
    public let total: Int
    public let records: [DictationRecord]
}

extension HistoryStore {
    /// Newest first. The total and the page come from one read, so they agree.
    public func dictations(_ filter: DictationFilter, limit: Int = 50, offset: Int = 0) throws -> DictationPage {
        try dbQueue.read { db in
            let request = Self.request(filter)
            return DictationPage(total: try request.fetchCount(db),
                                 records: try request.order(Column("createdAt").desc, Column("id").desc)
                                     .limit(max(0, limit), offset: max(0, offset)).fetchAll(db))
        }
    }

    public func dictation(id: Int64) throws -> DictationRecord? {
        try dbQueue.read { db in try DictationRecord.fetchOne(db, key: id) }
    }

    private static func request(_ filter: DictationFilter) -> QueryInterfaceRequest<DictationRecord> {
        var request = DictationRecord.all()
        if TextSearch(filter.query) != nil {
            let matches = SearchFunctions.matches
            request = request.filter(matches(Column("finalText"), filter.query) || matches(Column("rawTranscript"), filter.query))
        }
        if let app = filter.app, TextSearch(app) != nil {
            let isAll = SearchFunctions.isAll
            request = request.filter(isAll(Column("appName"), app) || isAll(Column("appBundleId"), app))
        }
        if let since = filter.since { request = request.filter(Column("createdAt") >= since) }
        if let until = filter.until { request = request.filter(Column("createdAt") < until) }
        if filter.withAudio { request = request.filter(Column("audioFilename") != nil) }
        return request
    }
}
