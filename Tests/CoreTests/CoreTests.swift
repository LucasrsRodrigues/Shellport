import Foundation
import SwiftData
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

@Suite("Importação do ~/.ssh/config")
@MainActor
struct ConfigImporterTests {
    let config = SSHConfig(contents: """
    Host *
      ServerAliveInterval 30
    Host prod-api-01
      HostName 10.0.1.21
      User deploy
      ProxyJump bastion
    Host bastion
      HostName bastion.acme.io
      User ubuntu
      Port 2222
    Host github.com
      IdentityFile ~/.ssh/gh
    """)

    @Test func curingaNaoViraHost() {
        let c = ConfigImporter.candidates(from: config, existingAliases: [])
        #expect(c.map(\.alias) == ["prod-api-01", "bastion", "github.com"])
        #expect(c.first { $0.alias == "github.com" }?.userIsDefault == true)
        #expect(c.first { $0.alias == "bastion" }?.port == 2222)
    }

    @Test func importaSemDuplicarEAgrupa() throws {
        let container = try LibraryStore.makeContainer(inMemory: true)
        let ctx = container.mainContext
        let first = ConfigImporter.candidates(from: config, existingAliases: [])
        let created = try ConfigImporter.apply(first, into: ctx)
        #expect(created.count == 3)

        // Segunda importação: tudo já existe, nada é criado.
        let existing = Set(try ctx.fetch(FetchDescriptor<HostRecord>()).map(\.alias))
        let again = ConfigImporter.candidates(from: config, existingAliases: existing)
        #expect(again.allSatisfy { $0.alreadyImported })
        let createdAgain = try ConfigImporter.apply(again, into: ctx)
        #expect(createdAgain.isEmpty)

        let hosts = try ctx.fetch(FetchDescriptor<HostRecord>())
        #expect(hosts.count == 3)
        #expect(Set(hosts.compactMap(\.group?.name)) == [ConfigImporter.groupName])
        let prod = try #require(hosts.first { $0.alias == "prod-api-01" })
        #expect(prod.proxyJump == ["bastion"])
        #expect(prod.source == "ssh_config")
        #expect(prod.secretRef == nil) // nenhum segredo vai para o banco
    }
}

@Suite("Busca e filtros")
@MainActor
struct HostQueryTests {
    func library() throws -> (ModelContainer, [HostRecord]) {
        let container = try LibraryStore.makeContainer(inMemory: true)
        let ctx = container.mainContext
        let g = GroupRecord(name: "Produção")
        let t = TagRecord(name: "postgres")
        ctx.insert(g); ctx.insert(t)
        let a = HostRecord(alias: "prod-api-01", hostname: "10.0.1.21", user: "deploy"); a.group = g; a.isFavorite = true
        let b = HostRecord(alias: "prod-db", hostname: "10.0.2.10", user: "postgres"); b.group = g; b.tags = [t]
        b.lastConnectedAt = Date().addingTimeInterval(-3600)
        let c = HostRecord(alias: "homelab", hostname: "192.168.1.50", user: "pi")
        c.lastConnectedAt = Date().addingTimeInterval(-60 * 24 * 3600)
        [a, b, c].forEach(ctx.insert)
        try ctx.save()
        return (container, [a, b, c])
    }

    @Test func buscaPorVariasPalavrasEmCamposDiferentes() throws {
        let (container, hosts) = try library()
        defer { withExtendedLifetime(container) {} }
        #expect(HostQuery.apply(.all, search: "prod 10.0.2", to: hosts).map(\.alias) == ["prod-db"])
        #expect(HostQuery.apply(.all, search: "PRODUÇÃO", to: hosts).count == 2) // nome do grupo, sem diferenciar caixa
        #expect(HostQuery.apply(.all, search: "postgres", to: hosts).map(\.alias) == ["prod-db"]) // usuário ou tag
        #expect(HostQuery.apply(.all, search: "nada", to: hosts).isEmpty)
    }

    @Test func filtrosDaBarraLateral() throws {
        let (container, hosts) = try library()
        defer { withExtendedLifetime(container) {} }
        #expect(HostQuery.apply(.favorites, search: "", to: hosts).map(\.alias) == ["prod-api-01"])
        #expect(HostQuery.apply(.recents, search: "", to: hosts).map(\.alias) == ["prod-db"]) // 60 dias atrás não é recente
        let gid = try #require(hosts[0].group?.id)
        #expect(HostQuery.apply(.group(gid), search: "", to: hosts).count == 2)
    }

    @Test func secoesPorGrupoComSemGrupoPorUltimo() throws {
        let (container, hosts) = try library()
        defer { withExtendedLifetime(container) {} }
        let s = HostQuery.sections(HostQuery.apply(.all, search: "", to: hosts))
        #expect(s.map(\.title) == ["Produção", "Sem grupo"])
    }
}
