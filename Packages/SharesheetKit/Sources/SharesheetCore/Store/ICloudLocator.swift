import Foundation

/// Which library is active and where it lives.
public struct LibraryLocation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case iCloud
        case local
    }

    public var root: URL
    public var kind: Kind

    public init(root: URL, kind: Kind) {
        self.root = root
        self.kind = kind
    }
}

/// Decides the active library. The local mode is sticky: once chosen, it stays until `setUsesLocal(false)`,
/// so entries written without iCloud do not disappear when iCloud returns.
struct LibraryRootResolver: Sendable {
    var iCloudContainer: @Sendable () -> URL?
    var localContainer: @Sendable () -> URL?
    var usesLocal: @Sendable () -> Bool
    var setUsesLocal: @Sendable (Bool) -> Void

    func resolve() -> LibraryLocation? {
        if usesLocal() {
            guard let local = localContainer().flatMap(Self.prepared) else { return nil }
            return LibraryLocation(root: local, kind: .local)
        }
        if let iCloud = iCloudContainer().flatMap(Self.prepared) {
            return LibraryLocation(root: iCloud, kind: .iCloud)
        }
        // iCloud is unavailable: continue in the local backup and remember the choice.
        guard let local = localContainer().flatMap(Self.prepared) else { return nil }
        setUsesLocal(true)
        return LibraryLocation(root: local, kind: .local)
    }

    /// The container's `Documents` with `Unsorted`, nil when the directories cannot be created.
    static func prepared(_ container: URL) -> URL? {
        let fm = FileManager.default
        let documents = container.appending(path: "Documents", directoryHint: .isDirectory)
        let unsorted = documents.appending(path: "Unsorted", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: unsorted, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return documents
    }
}

public enum ICloudLocator {
    /// From the app's or extension's Info.plist, where the project derives it from the team.
    public static let containerIdentifier = Bundle.main.object(forInfoDictionaryKey: "SharesheetICloudContainer") as? String
        ?? "iCloud.Sharesheet"

    private static let localModeKey = "useLocalLibrary"

    /// The active library's `Documents` directory (with `Unsorted` created): the remembered local library,
    /// else iCloud, switching to the local backup when iCloud is unavailable. Nil without either.
    public static func location() async -> LibraryLocation? {
        let resolver = resolver()
        return await Task.detached { resolver.resolve() }.value
    }

    /// The active library root, see `location()`.
    public static func libraryRoot() async -> URL? {
        await location()?.root
    }

    /// Remembers that the next resolution should use iCloud again.
    public static func useICloudLibrary() {
        defaults().set(false, forKey: localModeKey)
    }

    /// Shared with the share extension, so both always use the same library.
    private static func defaults() -> UserDefaults {
        UserDefaults(suiteName: AppGroup.identifier) ?? .standard
    }

    private static func resolver() -> LibraryRootResolver {
        LibraryRootResolver(
            iCloudContainer: {
                FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier)
            },
            localContainer: { localContainer() },
            usesLocal: { defaults().bool(forKey: localModeKey) },
            setUsesLocal: { defaults().set($0, forKey: localModeKey) })
    }

    /// The device's backup library; in the simulator the existing `SimulatorLibrary`, which never has iCloud.
    private static func localContainer() -> URL? {
        guard let container = AppGroup.containerURL() else { return nil }
        #if targetEnvironment(simulator)
        return container.appending(path: "SimulatorLibrary", directoryHint: .isDirectory)
        #else
        return container.appending(path: "LocalLibrary", directoryHint: .isDirectory)
        #endif
    }
}
