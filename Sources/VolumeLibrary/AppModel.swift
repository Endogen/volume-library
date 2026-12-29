import AppKit
import Observation
import VolumeCore

enum Activity {
    case creating, unlocking, ejecting

    var label: String {
        switch self {
        case .creating: "Creating…"
        case .unlocking: "Unlocking…"
        case .ejecting: "Ejecting…"
        }
    }
}

@MainActor @Observable
final class AppModel {
    var volumes: [SavedVolume] = []
    var state = MountState()
    var backendInfo: BackendInfo?
    var setupMessage: String?
    var notice: String?
    /// Belongs to the unlock window, so a failed attempt does not linger in the library.
    var unlockError: String?
    private(set) var busyPath: String?
    private(set) var activity: Activity?
    /// Mounts this app made read-only. The saved preference says nothing about mounts made elsewhere.
    private var readOnlyMounts: [Mount] = []
    /// Observed separately from the mount list so reconnecting a disk updates its rows.
    private var missing: Set<UUID> = []
    @ObservationIgnored private var refreshID: UUID?
    var demo = false
    var libraryLoadFailed = false
    var appPath: String {
        didSet { UserDefaults.standard.set(appPath, forKey: "veraCryptAppPath") }
    }
    private var backend: any VolumeBackend
    private let store: LibraryStore

    init(backend: (any VolumeBackend)? = nil, store: LibraryStore? = nil) {
        let initialPath = UserDefaults.standard.string(forKey: "veraCryptAppPath") ?? "/Applications/VeraCrypt.app"
        appPath = initialPath
        self.backend = backend ?? VeraCryptBackend(appURL: URL(fileURLWithPath: initialPath))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.store = store ?? LibraryStore(url: support.appendingPathComponent("VolumeLibrary/library.json"))
        loadLibrary()
    }

    var canCreate: Bool { !demo && busyPath == nil && !libraryLoadFailed }
    var mountedCount: Int { state.mounts.count }
    var canOperate: Bool { backendInfo != nil && state.isFresh && busyPath == nil }
    var managedMounts: [Mount] { state.ejectTargets }
    var favorites: [SavedVolume] { volumes.filter { $0.favorite && mount(for: $0) == nil } }
    var mountedVolumes: [SavedVolume] { volumes.filter { mount(for: $0) != nil } }
    var externalMounts: [Mount] { state.mounts.filter { m in !volumes.contains { $0.path == m.container } } }

    func mount(for volume: SavedVolume) -> Mount? { state.mounts.first { $0.container == volume.path } }
    func isAvailable(_ volume: SavedVolume) -> Bool { !missing.contains(volume.id) }
    private func updateAvailability() {
        let current = Set(volumes.filter {
            demo ? $0.path == "/Demo/Travel.hc" : !FileManager.default.fileExists(atPath: $0.path)
        }.map(\.id))
        if missing != current { missing = current }
    }
    var statusSummary: String {
        if state.isFresh { return "\(mountedCount) mounted" }
        return setupMessage == nil ? "Checking mount status…" : "Mount status unknown"
    }
    func subtitle(for volume: SavedVolume) -> String {
        if busyPath == volume.path, let activity { return activity.label }
        if !isAvailable(volume), mount(for: volume) == nil { return "Unavailable" }
        if !state.isFresh { return mount(for: volume) == nil ? "Status unknown" : "Last seen mounted" }
        if let mount = mount(for: volume) {
            if mount.mountPoint == nil { return "Partially attached" }
            return state.managedPaths.contains(volume.path) && readOnlyMounts.contains(mount) ? "Mounted read-only" : "Mounted"
        }
        return "Locked"
    }

    func reconnect() async {
        guard busyPath == nil else { return }
        refreshID = nil
        if !demo { backend = VeraCryptBackend(appURL: URL(fileURLWithPath: appPath)) }
        backendInfo = nil
        setupMessage = nil
        await refresh()
    }

    func refresh() async {
        updateAvailability()
        guard busyPath == nil, refreshID == nil else { return }
        let id = UUID()
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        let source = backend
        do {
            let info: BackendInfo
            if let known = backendInfo { info = known }
            else { info = try await source.probe() }
            let mounts = try await source.list()
            guard refreshID == id else { return }
            if backendInfo != info { backendInfo = info }
            if !state.isFresh || state.mounts.count != mounts.count || !mounts.allSatisfy(state.mounts.contains) {
                state.apply(mounts)
            }
            if setupMessage != nil { setupMessage = nil }
        } catch {
            guard refreshID == id else { return }
            if state.isFresh { state.invalidate() }
            let message = readable(error)
            if setupMessage != message { setupMessage = message }
            if backendInfo != nil { backendInfo = nil }
        }
    }

    private func beginOperation(_ activity: Activity, at path: String) {
        // The operation performs its own checks. Discard any earlier poll still in flight.
        refreshID = nil
        busyPath = path
        self.activity = activity
    }
    private func endOperation() {
        busyPath = nil
        activity = nil
    }

    func setDemo(_ enabled: Bool) async {
        guard busyPath == nil else { return }
        // Do not abandon tracking of real mounts by changing backend.
        guard demo || state.managedPaths.isEmpty else {
            notice = "Eject your managed volumes before entering demo mode."
            return
        }
        demo = enabled
        notice = nil
        state = MountState()
        if enabled {
            backend = DemoBackend()
            volumes = [SavedVolume(name: "Personal", path: "/Demo/Personal.hc"),
                       SavedVolume(name: "Archive", path: "/Demo/Archive.hc"),
                       SavedVolume(name: "Travel", path: "/Demo/Travel.hc")]
        } else { loadLibrary() }
        await reconnect()
        if enabled { state.adopt("/Demo/Personal.hc") }
    }

    func unlock(_ volume: SavedVolume, password: String, readOnly: Bool, openAfter: Bool) async -> Bool {
        guard canOperate else { return false }
        beginOperation(.unlocking, at: volume.path)
        notice = nil
        unlockError = nil
        defer { endOperation() }
        guard await verifyBackend() else {
            unlockError = setupMessage
            return false
        }
        do {
            state.apply(try await backend.list())
            guard mount(for: volume) == nil else {
                unlockError = "This volume is already mounted. Its status has been refreshed."
                return false
            }
            try await backend.mount(path: volume.path, password: password, readOnly: readOnly)
            state.apply(try await backend.list())
            guard let mounted = mount(for: volume) else { throw IntegrationError.operationFailed }
            readOnlyMounts.removeAll { $0.container == volume.path }
            if readOnly { readOnlyMounts.append(mounted) }
            state.adopt(volume.path)
            if mounted.mountPoint == nil {
                unlockError = "The encrypted volume attached, but its filesystem did not mount. Eject it before trying again."
                return false
            }
            update(volume.id) { $0.readOnly = readOnly; $0.openAfterMount = openAfter }
            if openAfter { openInFinder(volume) }
            return true
        } catch {
            unlockError = readable(error)
            await reconcileAfterFailure()
            return false
        }
    }

    func eject(_ mount: Mount) async -> Bool {
        guard canOperate, state.managedPaths.contains(mount.container) else { return false }
        beginOperation(.ejecting, at: mount.container)
        notice = nil
        defer { endOperation() }
        guard await verifyBackend() else { return false }
        do {
            state.apply(try await backend.list())
            guard state.mounts.contains(mount), state.managedPaths.contains(mount.container) else {
                notice = "The mount changed. Review its refreshed status before ejecting."
                return false
            }
            try await backend.unmount(path: mount.container)
            state.apply(try await backend.list())
            guard !state.mounts.contains(where: { $0.container == mount.container }) else {
                throw IntegrationError.operationFailed
            }
            return true
        } catch {
            notice = readable(error)
            await reconcileAfterFailure()
            return false
        }
    }

    func ejectAll() async -> Bool {
        let targets = managedMounts
        guard !targets.isEmpty else { return state.isFresh }
        for mount in targets {
            if !(await eject(mount)) { return false }
        }
        return state.isFresh && state.ejectTargets.isEmpty
    }

    func adopt(_ mount: Mount) {
        readOnlyMounts.removeAll { $0.container == mount.container }
        state.adopt(mount.container)
    }

    func create(at url: URL, sizeMiB: Int, password: String) async throws {
        guard canCreate, let installed = backend as? VeraCryptBackend else {
            throw CocoaError(.userCancelled)
        }
        beginOperation(.creating, at: url.path)
        defer { endOperation() }
        try await installed.create(at: url, sizeMiB: sizeMiB, password: password)
        notice = nil
        add(url)
    }

    func add(_ url: URL, replacing id: UUID? = nil) {
        guard !libraryLoadFailed else { notice = "The saved library could not be read. Its file has been preserved."; return }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        do {
            try BackendContract.validatePath(resolved.path)
            guard !volumes.contains(where: { $0.path == resolved.path && $0.id != id }) else {
                notice = "This volume is already in your library."
                return
            }
            let bookmark = try resolved.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            if let id {
                update(id) {
                    // Write access was confirmed for the previous file, which may not be this one.
                    if $0.path != resolved.path { $0.readOnly = true }
                    $0.path = resolved.path
                    $0.bookmark = bookmark
                }
            } else {
                volumes.append(SavedVolume(name: resolved.deletingPathExtension().lastPathComponent,
                                           path: resolved.path, bookmark: bookmark))
                persist()
            }
            updateAvailability()
        } catch { notice = "Couldn’t save this file reference. Choose a readable local container file." }
    }

    func update(_ id: UUID, change: (inout SavedVolume) -> Void) {
        guard let index = volumes.firstIndex(where: { $0.id == id }) else { return }
        change(&volumes[index])
        persist()
    }
    func remove(_ id: UUID) {
        guard let volume = volumes.first(where: { $0.id == id }), mount(for: volume) == nil, busyPath == nil else { return }
        volumes.removeAll { $0.id == id }
        persist()
    }
    func openInFinder(_ volume: SavedVolume) {
        guard let mount = mount(for: volume) else { return }
        openInFinder(mount)
    }
    func openInFinder(_ mount: Mount) {
        guard !demo else { notice = "This demo volume has no files."; return }
        guard state.isFresh, state.mounts.contains(mount), let path = mount.mountPoint else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            notice = "The mount directory is unavailable. Refresh the volume status."
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func loadLibrary() {
        do {
            volumes = try store.load().map(resolveBookmark)
            libraryLoadFailed = false
        } catch {
            volumes = []
            libraryLoadFailed = true
            notice = "The saved library could not be read. It has been left untouched."
        }
        updateAvailability()
    }
    private func resolveBookmark(_ volume: SavedVolume) -> SavedVolume {
        guard let data = volume.bookmark else { return volume }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return volume }
        var result = volume
        result.path = url.path
        if stale { result.bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
        return result
    }
    private func persist() {
        guard !demo, !libraryLoadFailed else { return }
        do { try store.save(volumes) }
        catch { notice = "Changes could not be saved. Check available disk space and permissions." }
    }
    private func verifyBackend() async -> Bool {
        do {
            backendInfo = try await backend.probe()
            return true
        } catch {
            backendInfo = nil
            state.invalidate()
            setupMessage = readable(error)
            return false
        }
    }
    private func reconcileAfterFailure() async {
        do { state.apply(try await backend.list()) }
        catch { state.invalidate() }
    }
    private func readable(_ error: Error) -> String {
        if let error = error as? IntegrationError { return error.localizedDescription }
        switch error as? BackendError {
        case .invalidPassword: return "Use a password of 1–128 UTF-8 bytes without line breaks or NUL characters."
        case .invalidPath: return "This file’s name or folder contains a line break, which VeraCrypt can’t handle. Rename it and try again."
        case .timedOut: return "VeraCrypt took too long. Check the refreshed mount status before trying again."
        case .malformedSnapshot: return "Mount status could not be read reliably. No volume will be assumed locked."
        default: return "Couldn’t communicate with VeraCrypt. Check its installation, then retry."
        }
    }
}
