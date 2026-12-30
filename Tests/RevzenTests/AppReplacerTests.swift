import Foundation
import Testing

@testable import Revzen

/// Copies small folders that stand for apps, in a temporary directory.
@MainActor
@Suite("AppReplacer.copy")
struct AppReplacerTests {
    private let folder: URL
    private var source: URL { folder.appending(path: "image/Revzen.app") }
    private var target: URL { folder.appending(path: "Applications/Revzen.app") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "revzen-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: folder.appending(path: "Applications"), withIntermediateDirectories: true)
    }

    private func makeApp(_ url: URL, content: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url.appending(path: "version"))
    }

    private func content(of app: URL) throws -> String {
        try String(contentsOf: app.appending(path: "version"), encoding: .utf8)
    }

    /// The names in the target folder. A leftover copy would show here.
    private func installedItems() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
    }

    @Test("An app is copied into a folder that has none, without the download mark")
    func emptyTarget() async throws {
        try makeApp(source, content: "new")
        let mark = "com.apple.quarantine"
        let value = Array("0083;00000000;Test;".utf8)
        try #require(setxattr(source.path, mark, value, value.count, 0, 0) == 0)
        try await AppReplacer.copy(source, to: target)
        #expect(try content(of: target) == "new")
        #expect(getxattr(target.path, mark, nil, 0, 0, 0) == -1)
        #expect(try installedItems() == ["Revzen.app"])
        #expect(try content(of: source) == "new")
        try FileManager.default.removeItem(at: folder)
    }

    @Test("An older app is replaced as a whole")
    func replacesOlder() async throws {
        try makeApp(source, content: "new")
        try makeApp(target, content: "old")
        try Data().write(to: target.appending(path: "only-in-old"))
        try await AppReplacer.copy(source, to: target)
        #expect(try content(of: target) == "new")
        #expect(!FileManager.default.fileExists(atPath: target.appending(path: "only-in-old").path))
        #expect(try installedItems() == ["Revzen.app"])
        try FileManager.default.removeItem(at: folder)
    }

    @Test("A failed copy leaves the installed app unchanged")
    func failedCopy() async throws {
        try makeApp(target, content: "old")
        await #expect(throws: ProcessRunner.Failure.self) { try await AppReplacer.copy(source, to: target) }
        #expect(try content(of: target) == "old")
        #expect(try installedItems() == ["Revzen.app"])
        try FileManager.default.removeItem(at: folder)
    }
}
