import Foundation
import Testing
@testable import Core
@testable import SSHKit

@MainActor
func waitUntil(_ timeout: Duration = .seconds(3), _ cond: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + timeout
    while ContinuousClock.now < end { if cond() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return cond()
}

@Suite("Painel SFTP", .serialized)
@MainActor
struct FileBrowserTests {
    @Test func comecaNoHomeComPastasPrimeiroEOcultosEscondidos() async {
        let b = FileBrowser(fileSystem: MemoryFileSystem.demo())
        await b.start()
        #expect(b.path == "/srv/api")
        #expect(b.visibleEntries.prefix(4).allSatisfy { $0.isDirectory })
        #expect(!b.visibleEntries.contains { $0.name == ".env.production" })
        b.showHidden = true
        #expect(b.visibleEntries.contains { $0.name == ".env.production" })
    }

    @Test func navegaVoltaESobe() async {
        let b = FileBrowser(fileSystem: MemoryFileSystem.demo())
        await b.start()
        await b.navigate(to: "/srv/api/logs")
        #expect(b.path == "/srv/api/logs")
        await b.goUp()
        #expect(b.path == "/srv/api")
        await b.goBack()
        #expect(b.path == "/srv/api/logs")
        await b.navigate(to: "/nao/existe")
        #expect(b.path == "/srv/api/logs")
        #expect(b.error != nil)
    }

    @Test func enviaArquivoEPastaRecursivaComProgresso() async throws {
        let fs = MemoryFileSystem.demo()
        let b = FileBrowser(fileSystem: fs)
        await b.start()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("up-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("site/css"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("ola".utf8).write(to: dir.appendingPathComponent("nota.txt"))
        try Data("a{}".utf8).write(to: dir.appendingPathComponent("site/css/app.css"))

        b.upload([dir.appendingPathComponent("nota.txt"), dir.appendingPathComponent("site")])
        #expect(await waitUntil { fs.contents("/srv/api/site/css/app.css") != nil && fs.contents("/srv/api/nota.txt") != nil })
        #expect(await waitUntil { b.transfers.count == 2 && b.transfers.allSatisfy { $0.state == .done } })
        #expect(b.transfers.first?.fraction == 1)
        #expect(await waitUntil { b.visibleEntries.contains { $0.name == "site" } })
    }

    @Test func baixaSemSobrescrever() async throws {
        let b = FileBrowser(fileSystem: MemoryFileSystem.demo())
        await b.start()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("down-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("já existe".utf8).write(to: dir.appendingPathComponent("Makefile"))
        let file = try #require(b.visibleEntries.first { $0.name == "Makefile" })
        b.download(file, toDirectory: dir)
        #expect(await waitUntil { FileManager.default.fileExists(atPath: dir.appendingPathComponent("Makefile 2").path) })
        #expect(try String(contentsOf: dir.appendingPathComponent("Makefile"), encoding: .utf8) == "já existe")
    }

    @Test func edicaoRapidaReenviaAoSalvar() async throws {
        let fs = MemoryFileSystem.demo()
        let b = FileBrowser(fileSystem: fs)
        await b.start()
        let file = try #require(b.visibleEntries.first { $0.name == "README.md" })
        var opened: URL?
        b.edit(file) { opened = $0 }
        #expect(await waitUntil { opened != nil })
        let local = try #require(opened)
        try await Task.sleep(for: .milliseconds(1100)) // garante mtime diferente
        try Data("# novo".utf8).write(to: local)
        #expect(await waitUntil(.seconds(4)) { fs.contents("/srv/api/README.md") == Data("# novo".utf8) })
        await b.close()
        #expect(!FileManager.default.fileExists(atPath: local.path))
    }

    @Test func criaRenomeiaEApaga() async {
        let b = FileBrowser(fileSystem: MemoryFileSystem.demo())
        await b.start()
        await b.makeDirectory(named: "tmp")
        #expect(b.visibleEntries.contains { $0.name == "tmp" })
        await b.makeDirectory(named: "a/b")
        #expect(b.error == "Nome inválido.")
        let readme = b.visibleEntries.first { $0.name == "README.md" }!
        await b.rename(readme, to: "LEIAME.md")
        #expect(b.visibleEntries.contains { $0.name == "LEIAME.md" })
        let tmp = b.visibleEntries.first { $0.name == "tmp" }!
        await b.delete(tmp)
        #expect(!b.visibleEntries.contains { $0.name == "tmp" })
    }

    @Test func caminhos() {
        #expect(RemotePath.join("/", "etc") == "/etc")
        #expect(RemotePath.join("/srv/api", "x") == "/srv/api/x")
        #expect(RemotePath.parent("/srv/api") == "/srv")
        #expect(RemotePath.parent("/srv") == "/")
        #expect(RemotePath.components("/srv/api").map(\.path) == ["/", "/srv", "/srv/api"])
    }
}
