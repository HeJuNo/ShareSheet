import Foundation
import Testing
@testable import SharesheetCore

/// The remembered mode a resolver reads and writes.
private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var flag: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

@Suite struct ICloudLocatorTests {
    private func preparedContainer(_ name: String) throws -> URL {
        let url = try makeTempDirectory().appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func resolver(iCloud: URL?, local: URL?, flag: FlagBox) -> LibraryRootResolver {
        LibraryRootResolver(
            iCloudContainer: { iCloud }, localContainer: { local },
            usesLocal: { flag.flag }, setUsesLocal: { flag.flag = $0 })
    }

    @Test func withoutICloudTheLocalLibraryIsUsedAndRemembered() throws {
        let local = try preparedContainer("SimulatorLibrary")
        let flag = FlagBox()
        let resolved = try #require(resolver(iCloud: nil, local: local, flag: flag).resolve())
        #expect(resolved.kind == .local)
        #expect(resolved.root == local.appending(path: "Documents", directoryHint: .isDirectory))
        #expect(flag.flag)
        #expect(FileManager.default.fileExists(atPath: resolved.root.appending(path: "Unsorted").path))
    }

    @Test func theLocalModeStaysEvenWhenICloudReturns() throws {
        let local = try preparedContainer("LocalLibrary")
        let cloud = try preparedContainer("iCloud")
        let flag = FlagBox()
        flag.flag = true
        let resolved = try #require(resolver(iCloud: cloud, local: local, flag: flag).resolve())
        #expect(resolved.kind == .local)
        #expect(resolved.root == local.appending(path: "Documents", directoryHint: .isDirectory))
    }

    @Test func afterSwitchingBackICloudIsUsed() throws {
        let local = try preparedContainer("LocalLibrary")
        let cloud = try preparedContainer("iCloud")
        let flag = FlagBox()
        let resolved = try #require(resolver(iCloud: cloud, local: local, flag: flag).resolve())
        #expect(resolved.kind == .iCloud)
        #expect(resolved.root == cloud.appending(path: "Documents", directoryHint: .isDirectory))
        #expect(!flag.flag)
    }

    @Test func withoutAnyContainerThereIsNoLibrary() throws {
        let flag = FlagBox()
        #expect(resolver(iCloud: nil, local: nil, flag: flag).resolve() == nil)
        #expect(!flag.flag)
    }
}
