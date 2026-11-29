import Foundation
import SwiftData
import Testing
@testable import Core
@testable import Storage

@Suite("Busca rápida ⌘K")
@MainActor
struct QuickSearchTests {
    func hosts() -> [HostRecord] {
        let now = Date()
        let a = HostRecord(alias: "prod-api-01", hostname: "10.0.1.21", user: "deploy")
        let b = HostRecord(alias: "prod-db-primary", hostname: "10.0.2.10", user: "postgres"); b.lastConnectedAt = now.addingTimeInterval(-60)
        let c = HostRecord(alias: "staging-api", hostname: "stg.acme.dev", user: "deploy")
        let d = HostRecord(alias: "api", hostname: "1.2.3.4", user: "root")
        return [a, b, c, d]
    }

    @Test func exatoPrefixoPedacoEndereco() {
        let h = hosts()
        #expect(QuickSearch.rank("api", hosts: h).map(\.alias) == ["api", "prod-api-01", "staging-api"])
        #expect(QuickSearch.rank("prod", hosts: h).map(\.alias) == ["prod-db-primary", "prod-api-01"]) // recente desempata
        #expect(QuickSearch.rank("postgres", hosts: h).map(\.alias) == ["prod-db-primary"])
        #expect(QuickSearch.rank("pa1", hosts: h).map(\.alias) == ["prod-api-01"]) // subsequência
        #expect(QuickSearch.rank("xyz", hosts: h).isEmpty)
    }

    @Test func semTextoMostraRecentesPrimeiro() {
        #expect(QuickSearch.rank("", hosts: hosts()).first?.alias == "prod-db-primary")
    }
}

@Suite("Cadastro de host")
struct HostValidationTests {
    @Test func camposObrigatoriosEAliasUnico() {
        #expect(HostValidation.issues(alias: "web", hostname: "h", port: 22, user: "u", otherAliases: []).isEmpty)
        #expect(HostValidation.issues(alias: "", hostname: "", port: 0, user: "", otherAliases: []).map(\.field) == ["alias", "hostname", "port", "user"])
        #expect(HostValidation.issues(alias: "meu host", hostname: "h", port: 22, user: "u", otherAliases: []).first?.field == "alias")
        #expect(HostValidation.issues(alias: "web", hostname: "h", port: 22, user: "u", otherAliases: ["web"]).first?.message == "Já existe um host com esse nome.")
    }

    @Test func aliasNovoNaoColide() {
        #expect(HostValidation.freshAlias(taken: []) == "novo-host")
        #expect(HostValidation.freshAlias(taken: ["novo-host", "novo-host-2"]) == "novo-host-3")
    }

    @Test func descobreChavesPrivadasEIgnoraPublicas() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n".utf8).write(to: dir.appendingPathComponent("id_ed25519"))
        try Data("ssh-ed25519 AAAA eu@mac\n".utf8).write(to: dir.appendingPathComponent("id_ed25519.pub"))
        try Data("-----BEGIN RSA PRIVATE KEY-----\n".utf8).write(to: dir.appendingPathComponent("legado"))
        try Data("Host *\n".utf8).write(to: dir.appendingPathComponent("config"))
        let keys = KeyDiscovery.privateKeys(in: dir)
        #expect(keys.map(\.name) == ["id_ed25519", "legado"])
        #expect(keys.first?.type == "ssh-ed25519")
    }
}
