import Foundation
import PorttyKit
import Testing
@testable import Portty

/// Demo Mode touches no live state and is never persisted (plan 05-01, CONTEXT D-06, RESEARCH Pitfall 7).
@MainActor
@Suite("DemoDirectoryTests", .serialized)
struct DemoDirectoryTests {
    private static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private static func defaultsKeys() -> Set<String> {
        Set(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?.keys.map { $0 } ?? [])
    }

    @Test func demoListsOnlyTheDemoMacs() async {
        let directory = HostDirectory.demo()
        #expect(directory.isDemo)
        await directory.refresh()
        #expect(directory.entries.map(\.id) == [DemoMac.laptop, DemoMac.studio])
        let studio = directory.entries.first { $0.id == DemoMac.studio }
        #expect(studio?.phase == .resolved(.ready))
        #expect(studio?.sessions.map(\.name) == ["build", "shell", "server"])
        #expect(directory.entries.first { $0.id == DemoMac.laptop }?.phase == .resolved(.nothingShared))
    }

    @Test func liveDirectoriesAreNotDemo() {
        #expect(!HostDirectory(makeBackend: { DemoMac.backend(for: $0) }).isDemo)
    }

    @Test func refreshWritesNoHostCacheAndNoDefaults() async {
        let url = HostCacheFile.defaultURL
        let files = FileManager.default
        let existed = files.fileExists(atPath: url.path)
        let modified = try? files.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let keys = Self.defaultsKeys()

        let directory = HostDirectory.demo()
        await directory.refresh()
        await directory.checkAgain(DemoMac.studio)
        await directory.refresh()

        #expect(files.fileExists(atPath: url.path) == existed)
        #expect((try? files.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) == modified)
        #expect(Self.defaultsKeys() == keys)
    }

    @Test func newDemoModeStartsOff() {
        let demo = DemoMode()
        #expect(!demo.isOn)
        #expect(demo.directory == nil)
    }

    @Test func exitStopsEveryDemoSessionAndDropsTheDirectory() async throws {
        let demo = DemoMode()
        demo.enter()
        let directory = try #require(demo.directory)
        #expect(directory.isDemo)
        await directory.refresh()
        let window = WorkspaceModel(directory: directory)
        window.activate()
        defer { window.close() }
        let host = try MacHost(DemoMac.studio)
        let build = SurfaceRef(host: host, kind: .session(id: "build"))
        let shell = SurfaceRef(host: host, kind: .session(id: "shell"))
        window.open(build)
        window.open(shell)
        let models = [build, shell].compactMap(window.terminalModel(for:))
        #expect(models.count == 2)
        await Self.waitUntil { models[1].status == .live }
        #expect(models[1].status == .live)

        demo.exit()

        #expect(!demo.isOn)
        #expect(demo.directory == nil)
        #expect(window.surface == nil)
        #expect(window.store.count == 0)
        await Self.waitUntil { models.allSatisfy { !$0.isRunning } }
        #expect(models.allSatisfy { !$0.isRunning })
    }
}
