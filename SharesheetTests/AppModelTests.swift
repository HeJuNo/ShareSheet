import Foundation
import Testing
@testable import Sharesheet
import SharesheetCore

/// Polls `condition` until it holds; records an issue and returns after `timeout` instead of hanging the run.
@MainActor
func waitUntil(
    _ what: String, timeout: Duration = .seconds(10), sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// The active library kind a model reads; changeable mid-test to simulate the switch.
private final class KindBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: LibraryLocation.Kind?

    init(_ kind: LibraryLocation.Kind?) { storage = kind }

    var kind: LibraryLocation.Kind? {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class BoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ value: Bool = false) { storage = value }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

@MainActor
struct ModelEnv {
    let base: URL
    let libraryRoot: URL
    let inbox: Inbox
    let index: LibraryIndex
    let store: FolderItemStore

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "AppModelTests-\(UUID().uuidString)")
        libraryRoot = base.appending(path: "Library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: libraryRoot.appending(path: "Unsorted"), withIntermediateDirectories: true)
        inbox = Inbox(root: base.appending(path: "Inbox", directoryHint: .isDirectory))
        index = try LibraryIndex(path: base.appending(path: "index.sqlite"))
        store = FolderItemStore(root: libraryRoot)
    }

    func model(
        iCloud: Bool = true, temporaryRoot: URL? = nil, redirects: MoveRedirects = MoveRedirects(),
        rulesRoot: URL? = nil, libraryKind: @escaping @Sendable () -> LibraryLocation.Kind? = { nil },
        useICloud: @escaping @Sendable () -> Void = {},
        resetLibrary: @escaping @Sendable () async -> Void = {}
    ) -> AppModel {
        let store = self.store
        return AppModel(
            storeFactory: { iCloud ? store : nil }, index: index, inbox: inbox, runner: nil,
            extensionTemporaryRoot: temporaryRoot, redirects: redirects,
            rulesRoot: { rulesRoot ?? base },
            libraryKind: { libraryKind() }, useICloudLibrary: useICloud, resetLibrary: resetLibrary)
    }

    func enqueueText(_ title: String) throws {
        let request = ShareRequest(
            entries: [ShareEntry(type: .text, title: title, content: "Body of \(title)")], collection: .unsorted)
        try inbox.enqueue(request, files: [:])
    }
}

@MainActor
struct AppModelTests {
    @Test func refreshImportsInboxAndIndexes() async throws {
        let env = try ModelEnv()
        try env.enqueueText("Shopping list")
        let model = env.model()

        await model.refresh()

        #expect(model.isICloudAvailable)
        #expect(model.counts.all == 1)
        #expect(model.counts.unsorted == 1)
        #expect(try env.inbox.pending().isEmpty)
        #expect(model.items(LibraryQuery(text: "shopping", scope: .all)).map(\.title) == ["Shopping list"])
        #expect(model.collections.contains(.unsorted))
    }

    @Test func refreshWithoutICloudKeepsInbox() async throws {
        let env = try ModelEnv()
        try env.enqueueText("Shopping list")
        let model = env.model(iCloud: false)

        await model.refresh()

        #expect(!model.isICloudAvailable)
        #expect(model.iCloudState == .unavailable)
        #expect(try env.inbox.pending().count == 1)
        #expect(model.counts.all == 0)
    }

    @Test func refreshPicksUpExternalMove() async throws {
        let env = try ModelEnv()
        let billa = CollectionPath(components: ["Billa"])
        let item = try await env.store.create(ItemDraft(type: .text, title: "Receipt", tags: ["groceries"]), in: .unsorted)
        _ = try await env.store.createCollection(named: "Billa", in: .root)
        let model = env.model()
        await model.refresh()
        #expect(model.items(LibraryQuery(scope: .collection(billa))).isEmpty)

        let source = env.libraryRoot.appending(path: item.id.relativePath)
        try FileManager.default.moveItem(at: source, to: env.libraryRoot.appending(path: "Billa/Receipt.md"))
        await model.refresh()

        #expect(model.items(LibraryQuery(scope: .collection(billa))).map(\.title) == ["Receipt"])
        #expect(model.counts.unsorted == 0)
        #expect(model.counts.byCollection[billa] == 1)
        #expect(model.collections.contains(billa))
        #expect(model.tags == ["groceries"])
    }

    @Test func concurrentRefreshesCoalesce() async throws {
        let env = try ModelEnv()
        try env.enqueueText("First")
        let model = env.model()

        async let one: Void = model.refresh()
        async let two: Void = model.refresh()
        _ = await (one, two)

        #expect(model.counts.all == 1)
        #expect(try env.inbox.pending().isEmpty)
    }

    @Test func refreshSweepsStaleExtensionTemporaryFiles() async throws {
        let env = try ModelEnv()
        let tmp = env.base.appending(path: "Tmp", directoryHint: .isDirectory)
        let stale = tmp.appending(path: "stale", directoryHint: .isDirectory)
        let fresh = tmp.appending(path: "fresh", directoryHint: .isDirectory)
        for folder in [stale, fresh] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: stale.path)
        let model = env.model(temporaryRoot: tmp)

        await model.refresh()

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func faviconIsLookedUpByFullHost() async throws {
        let env = try ModelEnv()
        _ = try await env.store.create(
            ItemDraft(type: .link, url: URL(string: "https://www.example.com/a")!, title: "Example"), in: .unsorted)
        try env.index.setFavicon(Data([1, 2, 3]), host: "www.example.com")
        let model = env.model()
        await model.refresh()

        let item = try #require(model.items(LibraryQuery(scope: .all)).first)
        #expect(model.favicon(for: item) == Data([1, 2, 3]))
    }

    @Test func togglingTheFavoriteUpdatesTheCounts() async throws {
        let env = try ModelEnv()
        _ = try await env.store.create(ItemDraft(type: .text, title: "Old", favorite: true), in: .unsorted)
        let model = env.model()
        await model.refresh()
        let item = try #require(model.items(LibraryQuery(scope: .all)).first)

        try await model.toggleFavorite(item)

        #expect(model.counts.favorites == 0)
        #expect(model.counts.all == 1)
    }

    @Test func iCloudStateIsUnknownUntilTheStoreAnswers() async throws {
        let env = try ModelEnv()
        let model = env.model()
        #expect(model.iCloudState == .unknown)
        #expect(!model.isICloudAvailable)

        await model.refresh()

        #expect(model.iCloudState == .available)
    }

    @Test func aLocalLibraryIsUsableAndShownAsLocal() async throws {
        let env = try ModelEnv()
        _ = try await env.store.create(ItemDraft(type: .text, title: "Local note"), in: .unsorted)
        let model = env.model(libraryKind: { .local })
        await model.refresh()
        #expect(model.iCloudState == .local)
        #expect(model.isUsingLocalLibrary)
        #expect(model.isLibraryAvailable)
        #expect(!model.isICloudAvailable)
        #expect(model.counts.all == 1)
    }

    @Test func aFailedSwitchKeepsTheLocalLibraryAndItsAnalysis() async throws {
        let env = try ModelEnv()
        let file = env.base.appending(path: "scan.pdf")
        try Data("%PDF".utf8).write(to: file)
        let item = try await env.store.create(
            ItemDraft(type: .document, title: "T", fileSource: file), in: .unsorted)
        try env.index.upsert(item)
        try env.index.setAnalysis(
            source: try #require(item.file), text: "x", keywords: [], suggestedTag: nil, qrCodes: ["Gutschein"])
        let kind = KindBox(.local)
        let model = env.model(libraryKind: { kind.kind }, useICloud: { /* still unavailable */ })
        await model.refresh()
        #expect(model.iCloudState == .local)

        await model.switchToICloudLibrary()

        #expect(model.iCloudState == .local)
        #expect(try env.index.analysis(forItem: item.id) != nil)
    }

    @Test func switchingLibrariesReplacesTheStore() async throws {
        let env = try ModelEnv()
        let rootB = env.base.appending(path: "LibraryB", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootB.appending(path: "Unsorted"), withIntermediateDirectories: true)
        let storeB = FolderItemStore(root: rootB)
        _ = try await storeB.create(ItemDraft(type: .text, title: "From B"), in: .unsorted)
        let kind = KindBox(.local)
        let switched = BoolBox()
        let model = AppModel(
            storeFactory: { switched.value ? storeB : env.store }, index: env.index, inbox: env.inbox, runner: nil,
            rulesRoot: { env.base }, libraryKind: { kind.kind },
            useICloudLibrary: { kind.kind = .iCloud; switched.value = true }, resetLibrary: {})
        await model.refresh()
        #expect(model.iCloudState == .local)
        #expect(model.items(LibraryQuery(scope: .all)).isEmpty)

        await model.switchToICloudLibrary()

        #expect(model.iCloudState == .available)
        #expect(model.items(LibraryQuery(scope: .all)).map(\.title) == ["From B"])
    }

    @Test func switchingBackToICloudDropsTheLocalAnalysis() async throws {
        let env = try ModelEnv()
        let file = env.base.appending(path: "scan.pdf")
        try Data("%PDF".utf8).write(to: file)
        let item = try await env.store.create(
            ItemDraft(type: .document, title: "T", fileSource: file), in: .unsorted)
        try env.index.upsert(item)
        try env.index.setAnalysis(
            source: try #require(item.file), text: "x", keywords: [], suggestedTag: nil, qrCodes: ["Gutschein"])
        let kind = KindBox(.local)
        let resets = Counter()
        let model = env.model(
            libraryKind: { kind.kind }, useICloud: { kind.kind = .iCloud },
            resetLibrary: { resets.increment() })
        await model.refresh()
        #expect(model.iCloudState == .local)
        #expect(try env.index.analysis(forItem: item.id)?.qrCodes == ["Gutschein"])

        await model.switchToICloudLibrary()

        #expect(model.iCloudState == .available)
        #expect(resets.value == 1)
        #expect(try env.index.analysis(forItem: item.id) == nil)
    }

    @Test func deletingAMissingItemThrows() async throws {
        let env = try ModelEnv()
        _ = try await env.store.create(ItemDraft(type: .text, title: "Gone"), in: .unsorted)
        let model = env.model()
        await model.refresh()
        let item = try #require(model.items(LibraryQuery(scope: .all)).first)
        try FileManager.default.removeItem(at: env.libraryRoot.appending(path: item.id.relativePath))

        await #expect(throws: (any Error).self) { try await model.delete(item.id) }
        await #expect(throws: (any Error).self) { try await model.toggleFavorite(item) }
    }

    @Test func creatingAReservedCollectionThrows() async throws {
        let env = try ModelEnv()
        let model = env.model()
        await model.refresh()

        for name in ["_attachments", ".hidden", "   "] {
            await #expect(throws: (any Error).self) { try await model.createCollection(named: name, in: .root) }
        }
        let created = try await model.createCollection(named: "Billa", in: .root)
        #expect(created == CollectionPath(components: ["Billa"]))
        #expect(model.collections.contains(created))
    }

    @Test func corruptInboxRequestIsCountedAsImportProblem() async throws {
        let env = try ModelEnv()
        let broken = env.base.appending(path: "Inbox/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appending(path: "request.json"))
        try env.enqueueText("Fine")
        let model = env.model()

        await model.refresh()

        #expect(model.lastImportProblemCount == 1)
        #expect(model.counts.all == 1)
    }

    @Test func pendingCaptureCountComesFromIndex() async throws {
        let env = try ModelEnv()
        _ = try await env.store.create(
            ItemDraft(type: .link, url: URL(string: "https://example.com")!, title: "Page", capture: .pending),
            in: .unsorted)
        _ = try await env.store.create(ItemDraft(type: .text, title: "Note"), in: .unsorted)
        let model = env.model()
        await model.refresh()

        #expect(model.pendingCaptureCount == 1)
    }

    @Test func retryFailedCapturesMakesFailedItemsPendingAgain() async throws {
        let env = try ModelEnv()
        let url = URL(string: "https://example.com/a")!
        let failed = try await env.store.create(ItemDraft(type: .link, url: url, title: "A", capture: .failed), in: .unsorted)
        let other = try await env.store.create(ItemDraft(type: .link, url: url, title: "B", capture: .failed), in: .unsorted)
        let done = try await env.store.create(ItemDraft(type: .link, url: url, title: "C", capture: .done), in: .unsorted)
        let model = env.model()
        await model.refresh()
        #expect(model.failedCaptureCount == 2)

        await model.retryFailedCaptures()

        #expect(try await env.store.item(failed.id).capture == .pending)
        #expect(try await env.store.item(other.id).capture == .pending)
        #expect(try await env.store.item(done.id).capture == .done)
        #expect(model.failedCaptureCount == 0)
        #expect(model.pendingCaptureCount == 2)
    }

    /// A file iCloud has not downloaded yet appears once the download lands; the caller waits for it.
    @Test func attachmentURLWaitsForAnEvictedFile() async throws {
        let env = try ModelEnv()
        let model = env.model()
        await model.refresh()
        let attachments = env.libraryRoot.appending(path: "_attachments")
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        let placeholder = attachments.appending(path: ".receipt.pdf.icloud")
        try Data().write(to: placeholder)

        Task {
            try await Task.sleep(for: .milliseconds(700))
            try Data("pdf".utf8).write(to: attachments.appending(path: "receipt.pdf"))
            try FileManager.default.removeItem(at: placeholder)
        }
        let url = await model.attachmentURL("_attachments/receipt.pdf")

        #expect(url?.lastPathComponent == "receipt.pdf")
    }

    @Test func attachmentURLGivesUpOnAFileThatNeverArrives() async throws {
        let env = try ModelEnv()
        let model = env.model()
        model.downloadTimeout = .milliseconds(300)
        await model.refresh()
        let attachments = env.libraryRoot.appending(path: "_attachments")
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        try Data().write(to: attachments.appending(path: ".gone.pdf.icloud"))

        #expect(await model.attachmentURL("_attachments/gone.pdf") == nil)
    }
}
