import Foundation
import GRDB

public enum LibraryScope: Hashable, Sendable {
    case all, unsorted, favorites, highlights
    case type(ItemType)
    /// Includes nested collections.
    case collection(CollectionPath)
}

public struct LibraryQuery: Sendable {
    public var text: String?
    public var scope: LibraryScope
    /// Items must carry all of these tags.
    public var tags: [String]
    /// Items must carry none of these tags.
    public var excludedTags: [String]

    public init(text: String? = nil, scope: LibraryScope, tags: [String] = [], excludedTags: [String] = []) {
        self.text = text
        self.scope = scope
        self.tags = tags
        self.excludedTags = excludedTags
    }
}

public struct IndexedItem: Identifiable, Equatable, Sendable {
    public var id: ItemID
    public var type: ItemType
    public var title: String
    public var url: URL?
    public var domain: String?
    public var file: String?
    public var tags: [String]
    public var created: Date
    public var capture: CaptureState?
    public var favorite: Bool
    public var hasHighlights: Bool

    public init(
        id: ItemID, type: ItemType, title: String, url: URL? = nil, domain: String? = nil,
        file: String? = nil, tags: [String] = [], created: Date, capture: CaptureState? = nil,
        favorite: Bool = false, hasHighlights: Bool = false
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.url = url
        self.domain = domain
        self.file = file
        self.tags = tags
        self.created = created
        self.capture = capture
        self.favorite = favorite
        self.hasHighlights = hasHighlights
    }
}

public struct LibraryCounts: Equatable, Sendable {
    public var all = 0, unsorted = 0, favorites = 0, highlights = 0
    public var brokenLinks = 0
    public var byType: [ItemType: Int] = [:]
    /// Nested counts roll up into every ancestor.
    public var byCollection: [CollectionPath: Int] = [:]

    public init() {}
}

public struct Keyword: Equatable, Hashable, Sendable, Codable {
    public var term: String
    public var score: Double

    public init(term: String, score: Double) {
        self.term = term
        self.score = score
    }
}

/// An item with a file or archive that has not been analysed yet. `source` is the file path, else the archive path.
public struct AnalysisCandidate: Equatable, Sendable {
    public var id: ItemID
    public var source: String
    public var isFile: Bool
}

public struct ItemAnalysis: Equatable, Sendable {
    public var keywords: [Keyword]
    public var suggestedTag: String?
    /// Contents of the QR codes read from the file, in document order.
    public var qrCodes: [String]
}

/// Rebuildable SQLite index of the Markdown library. Written by the app, opened read-only by the share extension.
public final class LibraryIndex: Sendable {
    private let pool: DatabasePool

    /// `observesSuspension`: the database lives in the shared App Group container, so a process holding it open
    /// while suspended is killed by the system (0xdead10cc). Such an index follows `suspend()` / `resume()`.
    public init(path: URL, readOnly: Bool = false, observesSuspension: Bool = false) throws {
        var config = Configuration()
        config.readonly = readOnly
        config.observesSuspensionNotifications = observesSuspension
        pool = try DatabasePool(path: path.path, configuration: config)
        if !readOnly { try Self.migrator.migrate(pool) }
    }

    /// Makes every observing index give up its locks and refuse access until `resume()`; call it before the
    /// process is suspended (going to the background, the end of a background task).
    public static func suspend() {
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
    }

    public static func resume() {
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "items") { t in
                t.autoIncrementedPrimaryKey("key")
                t.column("id", .text).notNull().unique()
                t.column("type", .text).notNull()
                t.column("title", .text).notNull()
                t.column("url", .text)
                t.column("domain", .text)
                t.column("file", .text)
                t.column("created", .double).notNull()
                t.column("capture", .text)
                t.column("favorite", .boolean).notNull()
                t.column("has_highlights", .boolean).notNull()
                t.column("collection", .text).notNull()
                t.column("note", .text).notNull()
                t.column("description", .text)
                t.column("highlights", .text).notNull()
                t.column("archive", .text)
            }
            try db.create(index: "items_created", on: "items", columns: ["created"])
            try db.create(index: "items_collection", on: "items", columns: ["collection"])
            try db.create(table: "item_tags") { t in
                t.column("item_id", .text).notNull().references("items", column: "id", onDelete: .cascade)
                t.column("tag", .text).notNull()
                t.column("position", .integer).notNull()
            }
            try db.create(index: "item_tags_item", on: "item_tags", columns: ["item_id"])
            try db.create(index: "item_tags_tag", on: "item_tags", columns: ["tag"])
            try db.create(table: "archive_text") { t in
                t.primaryKey("archive", .text)
                t.column("text", .text).notNull()
            }
            try db.create(table: "favicons") { t in
                t.primaryKey("host", .text)
                t.column("data", .blob).notNull()
            }
            try db.create(virtualTable: "items_fts", using: FTS5()) { t in
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("title")
                t.column("note")
                t.column("description")
                t.column("url")
                t.column("highlights")
                t.column("archive_text")
            }
        }
        // Analysis rows are keyed by source path and deliberately not tied to `items`: re-indexing deletes and
        // re-inserts item rows, and the analysis has to survive that.
        migrator.registerMigration("v2") { db in
            try db.create(table: "analysis") { t in
                t.primaryKey("source", .text)
                t.column("doc_text", .text).notNull().defaults(to: "")
                t.column("keywords_json", .text).notNull().defaults(to: "[]")
                t.column("suggested_tag", .text)
            }
            try db.drop(table: "items_fts")
            try db.create(virtualTable: "items_fts", using: FTS5()) { t in
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("title")
                t.column("note")
                t.column("description")
                t.column("url")
                t.column("highlights")
                t.column("archive_text")
                t.column("doc_text")
                t.column("keywords")
            }
            // The analysis table is new and empty here, so no document text exists yet; the current refresh reads
            // the qr_text column (added in v5) that must not be referenced while migrating through v2.
            for key in try Int64.fetchAll(db, sql: "SELECT key FROM items") {
                try db.execute(sql: """
                    INSERT INTO items_fts(rowid, title, note, description, url, highlights, archive_text, doc_text, keywords)
                    SELECT items.key, items.title, items.note, COALESCE(items.description, ''), COALESCE(items.url, ''),
                           items.highlights,
                           COALESCE((SELECT text FROM archive_text WHERE archive = items.archive), ''), '', ''
                    FROM items WHERE items.key = ?
                    """, arguments: [key])
            }
        }
        migrator.registerMigration("v3") { db in
            try db.create(table: "item_fields") { t in
                t.column("item_id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("type", .text).notNull()
                t.column("text", .text)
                t.column("number", .double)
                t.column("date", .double)
            }
            try db.create(index: "item_fields_item", on: "item_fields", columns: ["item_id"])
            try db.create(index: "item_fields_name", on: "item_fields", columns: ["name"])
        }
        migrator.registerMigration("v4") { db in
            try db.create(table: "link_checks") { t in
                t.primaryKey("url", .text)
                t.column("status", .text).notNull()
                t.column("http_status", .integer)
                t.column("checked", .double).notNull()
            }
        }
        // QR payloads per analysed file, JSON; payloads may contain line breaks, so not one per line.
        migrator.registerMigration("v5") { db in
            try db.alter(table: "analysis") { t in
                t.add(column: "qr_text", .text).notNull().defaults(to: "[]")
            }
        }
        return migrator
    }

    // MARK: Writing

    public func replaceAll(with items: [Item]) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM items_fts")
            try db.execute(sql: "DELETE FROM item_tags")
            try db.execute(sql: "DELETE FROM item_fields")
            try db.execute(sql: "DELETE FROM items")
            for item in items { try Self.insert(item, db) }
            // Analysis of files and pages that no item has any more (deleted here or on another device).
            try db.execute(sql: """
                DELETE FROM analysis WHERE NOT EXISTS (
                    SELECT 1 FROM items WHERE items.file = analysis.source OR items.archive = analysis.source)
                """)
            // Checks for URLs no item carries any more (deleted or changed meanwhile).
            try db.execute(sql: """
                DELETE FROM link_checks WHERE url NOT IN (
                    SELECT url FROM items WHERE url IS NOT NULL)
                """)
        }
    }

    public func upsert(_ item: Item) throws {
        try pool.write { db in
            try Self.delete(item.id, db)
            try Self.insert(item, db)
        }
    }

    /// Gives the files an item now refers to the analysis and archive text of the paths they were moved or copied from.
    /// Call before indexing the item at its new paths.
    public func carryAttachmentData(_ moves: [AttachmentMove]) throws {
        guard !moves.isEmpty else { return }
        try pool.write { db in
            for move in moves {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO archive_text(archive, text) SELECT ?, text FROM archive_text WHERE archive = ?",
                    arguments: [move.to, move.from])
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO analysis(source, doc_text, keywords_json, suggested_tag, qr_text)
                        SELECT ?, doc_text, keywords_json, suggested_tag, qr_text FROM analysis WHERE source = ?
                        """, arguments: [move.to, move.from])
            }
        }
    }

    public func remove(_ id: ItemID) throws {
        try pool.write { db in try Self.delete(id, db) }
    }

    public func setArchiveText(_ text: String, forArchive path: String) throws {
        try pool.write { db in
            try db.execute(
                sql: "INSERT INTO archive_text(archive, text) VALUES (?, ?) ON CONFLICT(archive) DO UPDATE SET text = excluded.text",
                arguments: [path, text])
            let keys = try Int64.fetchAll(db, sql: "SELECT key FROM items WHERE archive = ?", arguments: [path])
            for key in keys { try Self.refreshFTS(key: key, db) }
        }
    }

    /// `text` is the extracted document text of a file, nil for an archive (its text lives in `archive_text`).
    public func setAnalysis(
        source: String, text: String?, keywords: [Keyword], suggestedTag: String?, qrCodes: [String] = []
    ) throws {
        let json = String(decoding: try JSONEncoder().encode(keywords), as: UTF8.self)
        let qrJSON = String(decoding: try JSONEncoder().encode(qrCodes), as: UTF8.self)
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO analysis(source, doc_text, keywords_json, suggested_tag, qr_text)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(source) DO UPDATE SET doc_text = excluded.doc_text,
                    keywords_json = excluded.keywords_json, suggested_tag = excluded.suggested_tag,
                    qr_text = excluded.qr_text
                """, arguments: [source, text ?? "", json, suggestedTag, qrJSON])
            try Self.refreshFTS(source: source, db)
        }
    }

    public func setSuggestedTag(_ tag: String?, forSource source: String) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE analysis SET suggested_tag = ? WHERE source = ?", arguments: [tag, source])
        }
    }

    /// Same as `setSuggestedTag(_:forSource:)`, for the source (file, else archive) of the item with this id.
    public func setSuggestedTag(_ tag: String?, forItem id: ItemID) throws {
        try pool.write { db in
            try db.execute(sql: """
                UPDATE analysis SET suggested_tag = ?
                WHERE source = (SELECT COALESCE(file, archive) FROM items WHERE id = ?)
                """, arguments: [tag, id.relativePath])
        }
    }

    /// Deletes the analysis row of `source` unless an item still has it as its file or archive. For a deleted
    /// item: a new file may reuse the name and must not inherit the old keywords.
    public func removeAnalysis(forSource source: String) throws {
        try pool.write { db in
            let inUse = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM items WHERE file = ?1 OR archive = ?1)
                """, arguments: [source]) ?? false
            guard !inUse else { return }
            try db.execute(sql: "DELETE FROM analysis WHERE source = ?", arguments: [source])
        }
    }

    public func clearAnalysis() throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM analysis")
            for key in try Int64.fetchAll(db, sql: "SELECT key FROM items") { try Self.refreshFTS(key: key, db) }
        }
    }

    public func setFavicon(_ data: Data, host: String) throws {
        try pool.write { db in
            try db.execute(
                sql: "INSERT INTO favicons(host, data) VALUES (?, ?) ON CONFLICT(host) DO UPDATE SET data = excluded.data",
                arguments: [host, data])
        }
    }

    // MARK: Reading

    public func favicon(host: String) throws -> Data? {
        try pool.read { db in
            try Data.fetchOne(db, sql: "SELECT data FROM favicons WHERE host = ?", arguments: [host])
        }
    }

    public func analysisCandidates() throws -> [AnalysisCandidate] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, file, archive FROM items
                WHERE COALESCE(file, archive) IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM analysis WHERE source = COALESCE(items.file, items.archive))
                ORDER BY created DESC, id
                """).map { row in
                let file: String? = row["file"]
                let archive: String? = row["archive"]
                return AnalysisCandidate(
                    id: ItemID(relativePath: row["id"]), source: (file ?? archive)!, isFile: file != nil)
            }
        }
    }

    public func analysis(forItem id: ItemID) throws -> ItemAnalysis? {
        try pool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT analysis.keywords_json, analysis.suggested_tag, analysis.qr_text FROM items
                JOIN analysis ON analysis.source = COALESCE(items.file, items.archive)
                WHERE items.id = ?
                """, arguments: [id.relativePath]) else { return nil }
            let json: String = row["keywords_json"]
            let keywords = (try? JSONDecoder().decode([Keyword].self, from: Data(json.utf8))) ?? []
            return ItemAnalysis(
                keywords: keywords.sorted { $0.score > $1.score }, suggestedTag: row["suggested_tag"],
                qrCodes: Self.qrCodes(from: row["qr_text"]))
        }
    }

    /// The document text of a file item plus its QR codes, or the archive text of a web item.
    public func analysisText(forItem id: ItemID) throws -> String? {
        try pool.read { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT file, archive FROM items WHERE id = ?", arguments: [id.relativePath]) else { return nil }
            if let file: String = row["file"] {
                guard let analysis = try Row.fetchOne(
                    db, sql: "SELECT doc_text, qr_text FROM analysis WHERE source = ?", arguments: [file])
                else { return nil }
                let text: String = analysis["doc_text"]
                return ([text] + Self.qrCodes(from: analysis["qr_text"]))
                    .filter { !$0.isEmpty }.joined(separator: "\n")
            }
            if let archive: String = row["archive"] {
                return try String.fetchOne(db, sql: "SELECT text FROM archive_text WHERE archive = ?", arguments: [archive])
            }
            return nil
        }
    }

    /// The QR payloads stored as JSON; unusable JSON reads as none.
    private static func qrCodes(from json: String?) -> [String] {
        guard let json else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    /// Matches exact tokens (one FTS query per term; no prefix matching).
    /// `documents`: items that have an analysis row, archive text or document text; `frequencies[term]`: how many of
    /// them contain the term in their document text, archive text or title.
    public func documentFrequencies(of terms: [String]) throws -> (documents: Int, frequencies: [String: Int]) {
        try pool.read { db in
            let isDocument = """
                (EXISTS (SELECT 1 FROM analysis WHERE source = COALESCE(items.file, items.archive))
                 OR EXISTS (SELECT 1 FROM archive_text WHERE archive = items.archive))
                """
            let documents = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM items WHERE \(isDocument)") ?? 0
            var frequencies: [String: Int] = [:]
            for term in terms {
                let cleaned = term.replacingOccurrences(of: "\"", with: "")
                guard !cleaned.isEmpty else { continue }
                frequencies[term] = try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM items JOIN items_fts ON items_fts.rowid = items.key
                    WHERE items_fts MATCH ? AND \(isDocument)
                    """, arguments: ["{doc_text archive_text title} : \"\(cleaned)\""]) ?? 0
            }
            return (documents, frequencies)
        }
    }

    public func search(_ query: LibraryQuery) throws -> [IndexedItem] {
        try pool.read { db in
            let filter = Self.filter(for: query)
            var sql = "SELECT items.* FROM items" + filter.join
            let args = filter.args
            let hasText = filter.hasText
            let conditions = filter.conditions
            if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
            // Columns: title, note, description, url, highlights, archive_text, doc_text, keywords.
            sql += hasText
                ? " ORDER BY bm25(items_fts, 8, 4, 3, 1, 3, 1, 1, 6), items.created DESC, items.id"
                : " ORDER BY items.created DESC, items.id"

            let rows = try Row.fetchAll(db, sql: sql, arguments: args)
            return try rows.map { try Self.indexedItem($0, db) }
        }
    }

    private static func indexedItem(_ row: Row, _ db: Database) throws -> IndexedItem {
        let id: String = row["id"]
        let tags = try String.fetchAll(
            db, sql: "SELECT tag FROM item_tags WHERE item_id = ? ORDER BY position", arguments: [id])
        return IndexedItem(
            id: ItemID(relativePath: id),
            type: ItemType(rawValue: row["type"]) ?? .link,
            title: row["title"],
            url: (row["url"] as String?).flatMap { URL(string: $0) },
            domain: row["domain"],
            file: row["file"],
            tags: tags,
            created: Date(timeIntervalSince1970: row["created"]),
            capture: (row["capture"] as String?).flatMap { CaptureState(rawValue: $0) },
            favorite: row["favorite"],
            hasHighlights: row["has_highlights"])
    }

    /// The join, conditions and arguments that narrow `items` to a query; shared by `search` and `fieldValues`.
    private static func filter(for query: LibraryQuery) -> (join: String, conditions: [String], args: StatementArguments, hasText: Bool) {
        var join = ""
        var conditions: [String] = []
        var args = StatementArguments()
        let match = ftsExpression(query.text)
        if let match {
            join += " JOIN items_fts ON items_fts.rowid = items.key"
            conditions.append("items_fts MATCH ?")
            args += [match]
        }
        switch query.scope {
        case .all: break
        case .unsorted:
            conditions.append("items.collection = ?")
            args += [CollectionPath.unsorted.relativePath]
        case .favorites: conditions.append("items.favorite = 1")
        case .highlights: conditions.append("items.has_highlights = 1")
        case .type(let type):
            conditions.append("items.type = ?")
            args += [type.rawValue]
        case .collection(let path):
            if !path.components.isEmpty {
                let name = path.relativePath
                conditions.append("(items.collection = ? OR substr(items.collection, 1, ?) = ?)")
                // SQLite substr counts code points, not grapheme clusters.
                args += [name, name.unicodeScalars.count + 1, name + "/"]
            }
        }
        for (tags, exists) in [(query.tags, "EXISTS"), (query.excludedTags, "NOT EXISTS")] {
            for tag in tags {
                conditions.append("\(exists) (SELECT 1 FROM item_tags WHERE item_id = items.id AND tag = ? COLLATE NOCASE)")
                args += [tag]
            }
        }
        return (join, conditions, args, match != nil)
    }

    /// The values of every number field over the items of `query`, by field name; only items that have the field
    /// count, and only `number` fields (a text field of the same name is not mixed in).
    public func fieldValues(_ query: LibraryQuery) throws -> [String: [Double]] {
        try pool.read { db in
            let filter = Self.filter(for: query)
            var sql = """
                SELECT item_fields.name AS name, item_fields.number AS number FROM items
                """ + filter.join + " JOIN item_fields ON item_fields.item_id = items.id AND item_fields.type = 'number'"
            if !filter.conditions.isEmpty { sql += " WHERE " + filter.conditions.joined(separator: " AND ") }
            var values: [String: [Double]] = [:]
            for row in try Row.fetchAll(db, sql: sql, arguments: filter.args) {
                values[row["name"], default: []].append(row["number"])
            }
            return values
        }
    }

    public func counts() throws -> LibraryCounts {
        try pool.read { db in
            var counts = LibraryCounts()
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, COALESCE(SUM(collection = ?), 0) AS u,
                       COALESCE(SUM(favorite), 0) AS f, COALESCE(SUM(has_highlights), 0) AS h FROM items
                """, arguments: [CollectionPath.unsorted.relativePath])!
            counts.all = row["n"]; counts.unsorted = row["u"]
            counts.favorites = row["f"]; counts.highlights = row["h"]
            counts.brokenLinks = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM items JOIN link_checks ON link_checks.url = items.url
                WHERE link_checks.status = ?
                """, arguments: [LinkStatus.broken.rawValue]) ?? 0
            for r in try Row.fetchAll(db, sql: "SELECT type, COUNT(*) AS n FROM items GROUP BY type") {
                if let type = ItemType(rawValue: r["type"]) { counts.byType[type] = r["n"] }
            }
            for r in try Row.fetchAll(db, sql: "SELECT collection, COUNT(*) AS n FROM items GROUP BY collection") {
                let n: Int = r["n"]
                var path: CollectionPath? = CollectionPath(
                    components: (r["collection"] as String).split(separator: "/").map(String.init))
                while let p = path, !p.components.isEmpty {
                    counts.byCollection[p, default: 0] += n
                    path = p.parent
                }
            }
            return counts
        }
    }

    /// Stores one check. `unknown` never replaces a known status, only the attempt date.
    public func recordLinkCheck(_ result: LinkCheckResult, for url: URL, checked: Date) throws {
        try pool.write { db in
            let key = url.absoluteString
            if result.status == .unknown,
               try String.fetchOne(db, sql: "SELECT status FROM link_checks WHERE url = ?", arguments: [key]) != nil {
                try db.execute(
                    sql: "UPDATE link_checks SET checked = ? WHERE url = ?",
                    arguments: [checked.timeIntervalSince1970, key])
                return
            }
            try db.execute(sql: """
                INSERT INTO link_checks (url, status, http_status, checked) VALUES (?, ?, ?, ?)
                ON CONFLICT(url) DO UPDATE SET
                    status = excluded.status,
                    http_status = excluded.http_status,
                    checked = excluded.checked
                """, arguments: [key, result.status.rawValue, result.httpStatus, checked.timeIntervalSince1970])
        }
    }

    public func linkCheck(for url: URL) throws -> StoredLinkCheck? {
        try pool.read { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT status, http_status, checked FROM link_checks WHERE url = ?",
                arguments: [url.absoluteString]),
                let status = LinkStatus(rawValue: row["status"])
            else { return nil }
            return StoredLinkCheck(
                status: status, httpStatus: row["http_status"],
                checked: Date(timeIntervalSince1970: row["checked"]))
        }
    }

    /// Distinct https URLs whose check is missing or older than `checkedBefore`, ordered by URL.
    public func linksToCheck(limit: Int, checkedBefore: Date) throws -> [URL] {
        try pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT items.url AS url FROM items
                LEFT JOIN link_checks ON link_checks.url = items.url
                WHERE items.url IS NOT NULL
                  AND items.url LIKE 'https://%'
                  AND (link_checks.checked IS NULL OR link_checks.checked < ?)
                ORDER BY items.url
                LIMIT ?
                """, arguments: [checkedBefore.timeIntervalSince1970, limit])
            return rows.compactMap { row in
                guard let string: String = row["url"] else { return nil }
                return URL(string: string)
            }
        }
    }

    public func brokenLinks() throws -> [BrokenLink] {
        try pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT items.*, link_checks.status AS check_status,
                       link_checks.http_status AS check_http_status, link_checks.checked AS check_checked
                FROM items JOIN link_checks ON link_checks.url = items.url
                WHERE link_checks.status = ?
                ORDER BY items.created DESC, items.id
                """, arguments: [LinkStatus.broken.rawValue])
            return try rows.map { row in
                BrokenLink(
                    item: try Self.indexedItem(row, db),
                    check: StoredLinkCheck(
                        status: LinkStatus(rawValue: row["check_status"]) ?? .unknown,
                        httpStatus: row["check_http_status"],
                        checked: Date(timeIntervalSince1970: row["check_checked"])))
            }
        }
    }

    /// The item whose URL equals `url` once tracking parameters are stripped from both.
    public func itemID(forURL url: URL) throws -> ItemID? {
        let target = URLCleaner.clean(url)
        return try pool.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT id, url FROM items WHERE domain IS ? AND url IS NOT NULL ORDER BY created",
                arguments: [target.displayDomain])
            for row in rows {
                let candidate: String = row["url"]
                if let candidateURL = URL(string: candidate), URLCleaner.clean(candidateURL) == target {
                    return ItemID(relativePath: row["id"])
                }
            }
            return nil
        }
    }

    public func allTags() throws -> [String] {
        try pool.read { db in
            try String.fetchAll(db, sql: "SELECT tag FROM item_tags GROUP BY tag ORDER BY COUNT(*) DESC, tag")
        }
    }

    /// One (tag, document text) pair per tag of every tagged document that has analysed text, newest first.
    public func taggedExamples(limit: Int) throws -> [(tag: String, text: String)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT item_tags.tag AS tag, analysis.doc_text AS text FROM items
                JOIN item_tags ON item_tags.item_id = items.id
                JOIN analysis ON analysis.source = items.file
                WHERE analysis.doc_text != ''
                ORDER BY items.created DESC, items.key DESC, item_tags.position LIMIT ?
                """, arguments: [limit]).map { (tag: $0["tag"], text: $0["text"]) }
        }
    }

    // MARK: Helpers

    /// `"tok"*` per whitespace-separated token, AND-ed; nil when there is nothing to match.
    private static func ftsExpression(_ text: String?) -> String? {
        let tokens = (text ?? "").split(whereSeparator: \.isWhitespace)
            .map { $0.replacingOccurrences(of: "\"", with: "") }
            .filter { !$0.isEmpty }
            .map { "\"\($0)\"*" }
        return tokens.isEmpty ? nil : tokens.joined(separator: " AND ")
    }

    private static func insert(_ item: Item, _ db: Database) throws {
        let id = item.id.relativePath
        try db.execute(sql: """
            INSERT INTO items(id, type, title, url, domain, file, created, capture, favorite, has_highlights,
                              collection, note, description, highlights, archive)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                id, item.type.rawValue, item.title, item.url?.absoluteString, item.url?.displayDomain, item.file,
                item.created.timeIntervalSince1970, item.capture?.rawValue, item.favorite, !item.highlights.isEmpty,
                item.id.collection.relativePath, item.note, item.description,
                item.highlights.joined(separator: "\n"), item.archive,
            ])
        let key = db.lastInsertedRowID
        for (position, tag) in item.tags.enumerated() {
            try db.execute(
                sql: "INSERT INTO item_tags(item_id, tag, position) VALUES (?, ?, ?)", arguments: [id, tag, position])
        }
        for (name, value) in item.fields {
            let (type, text, number, date): (String, String?, Double?, Double?) = switch value {
            case .number(let number): ("number", nil, number, nil)
            case .date(let date): ("date", nil, nil, date.timeIntervalSince1970)
            case .text(let text): ("text", text, nil, nil)
            }
            try db.execute(
                sql: "INSERT INTO item_fields(item_id, name, type, text, number, date) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [id, name, type, text, number, date])
        }
        try refreshFTS(key: key, db)
    }

    private static func delete(_ id: ItemID, _ db: Database) throws {
        if let key = try Int64.fetchOne(db, sql: "SELECT key FROM items WHERE id = ?", arguments: [id.relativePath]) {
            try db.execute(sql: "DELETE FROM items_fts WHERE rowid = ?", arguments: [key])
        }
        try db.execute(sql: "DELETE FROM item_tags WHERE item_id = ?", arguments: [id.relativePath])
        try db.execute(sql: "DELETE FROM item_fields WHERE item_id = ?", arguments: [id.relativePath])
        try db.execute(sql: "DELETE FROM items WHERE id = ?", arguments: [id.relativePath])
    }

    private static func refreshFTS(key: Int64, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM items_fts WHERE rowid = ?", arguments: [key])
        let analysis = try Row.fetchOne(db, sql: """
            SELECT analysis.doc_text, analysis.keywords_json, analysis.qr_text FROM items
            JOIN analysis ON analysis.source = COALESCE(items.file, items.archive) WHERE items.key = ?
            """, arguments: [key])
        let docText: String = analysis?["doc_text"] ?? ""
        let json: String = analysis?["keywords_json"] ?? "[]"
        let qrJSON: String = analysis?["qr_text"] ?? "[]"
        let keywords = ((try? JSONDecoder().decode([Keyword].self, from: Data(json.utf8))) ?? [])
            .map(\.term).joined(separator: " ")
        // QR payloads are searchable like document text; analysis.doc_text itself stays untouched.
        let ftsText = ([docText] + Self.qrCodes(from: qrJSON))
            .filter { !$0.isEmpty }.joined(separator: "\n")
        try db.execute(sql: """
            INSERT INTO items_fts(rowid, title, note, description, url, highlights, archive_text, doc_text, keywords)
            SELECT items.key, items.title, items.note, COALESCE(items.description, ''), COALESCE(items.url, ''),
                   items.highlights, COALESCE((SELECT text FROM archive_text WHERE archive = items.archive), ''), ?, ?
            FROM items WHERE items.key = ?
            """, arguments: [ftsText, keywords, key])
    }

    private static func refreshFTS(source: String, _ db: Database) throws {
        let keys = try Int64.fetchAll(
            db, sql: "SELECT key FROM items WHERE COALESCE(file, archive) = ?", arguments: [source])
        for key in keys { try refreshFTS(key: key, db) }
    }

}
