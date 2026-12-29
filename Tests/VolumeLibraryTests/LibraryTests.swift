import Foundation
import Testing
@testable import VolumeCore
@testable import VolumeLibrary

private actor RejectingBackend: VolumeBackend {
    func probe() -> BackendInfo { BackendInfo(version: "test", flavor: "test") }
    func list() -> [Mount] { [] }
    func mount(path: String, password: String, readOnly: Bool) throws { throw IntegrationError.credentials }
    func unmount(path: String) {}
}

/// Owns a temporary folder with two placeholder files. Never touches the user's library.
@MainActor private final class Fixture {
    let directory: URL
    let model: AppModel
    var first: URL { directory.appendingPathComponent("First.hc") }
    var second: URL { directory.appendingPathComponent("Second.hc") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        model = AppModel(backend: RejectingBackend(), store: LibraryStore(url: directory.appendingPathComponent("library.json")))
        try Data("a".utf8).write(to: first)
        try Data("b".utf8).write(to: second)
        model.add(first)
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor @Test func routineCheckNoticesDisconnectedAndReconnectedFiles() async throws {
    let fixture = try Fixture()
    let volume = try #require(fixture.model.volumes.first)
    await fixture.model.refresh()
    #expect(fixture.model.isAvailable(volume))
    let parked = fixture.directory.appendingPathComponent("parked")
    try FileManager.default.moveItem(at: fixture.first, to: parked)
    await fixture.model.refresh()
    #expect(fixture.model.subtitle(for: volume) == "Unavailable")
    try FileManager.default.moveItem(at: parked, to: fixture.first)
    await fixture.model.refresh()
    #expect(fixture.model.subtitle(for: volume) == "Locked")
}

@MainActor @Test func locatingAnotherFileDropsConfirmedWriteAccess() throws {
    let fixture = try Fixture()
    let id = try #require(fixture.model.volumes.first?.id)
    fixture.model.update(id) { $0.readOnly = false }
    fixture.model.add(fixture.first, replacing: id)
    #expect(fixture.model.volumes.first?.readOnly == false)
    fixture.model.add(fixture.second, replacing: id)
    #expect(fixture.model.volumes.first?.name == "First")
    #expect(fixture.model.volumes.first?.readOnly == true)
}

@MainActor @Test func failedUnlockStaysInTheUnlockWindow() async throws {
    let fixture = try Fixture()
    let volume = try #require(fixture.model.volumes.first)
    await fixture.model.refresh()
    #expect(await !fixture.model.unlock(volume, password: "test", readOnly: true, openAfter: false))
    #expect(fixture.model.unlockError != nil)
    #expect(fixture.model.notice == nil)
    #expect(fixture.model.busyPath == nil)
    #expect(fixture.model.activity == nil)
}
