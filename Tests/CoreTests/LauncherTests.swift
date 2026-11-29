import Foundation
import Testing
@testable import Core
@testable import Storage

@Suite("Busca do atalho global")
@MainActor
struct LauncherTests {
    func library() throws -> (ModelContextHolder, [HostRecord], [TunnelRecord], [SnippetRecord]) {
        let holder = try ModelContextHolder()
        let prod = GroupRecord(name: "Produção")
        let db = HostRecord(alias: "prod-db-primary", hostname: "10.0.2.10", user: "postgres"); db.group = prod
        let stg = HostRecord(alias: "staging-db", hostname: "10.1.2.10", user: "postgres")
        let api = HostRecord(alias: "prod-api-01", hostname: "10.0.1.21", user: "deploy"); api.isFavorite = true; api.group = prod
        let pi = HostRecord(alias: "homelab-pi", hostname: "192.168.0.5", user: "pi"); pi.isFavorite = true
        let hosts = [db, stg, api, pi]
        let pg = TunnelRecord(name: "Postgres de produção", hostID: db.id, kind: "local", listenPort: 5433, targetHost: "10.0.2.10", targetPort: 5432)
        let hook = TunnelRecord(name: "Webhook", hostID: api.id, kind: "remote", listenPort: 9000, targetHost: "localhost", targetPort: 3000)
        let orphan = TunnelRecord(name: "db velho", hostID: UUID(), kind: "local", listenPort: 1, targetHost: "x", targetPort: 1)
        let disk = SnippetRecord(name: "Uso de disco", command: "df -h /"); disk.lastUsedAt = Date()
        let restart = SnippetRecord(name: "Reiniciar serviço", command: "sudo systemctl restart {{serviço}}") // sem padrão: fica de fora
        let old = SnippetRecord(name: "Portas", command: "ss -tulpn"); old.lastUsedAt = Date().addingTimeInterval(-86_400)
        return (holder, hosts, [pg, hook, orphan], [disk, restart, old])
    }

    @Test func hostsEDepoisAcoes() throws {
        let (h, hosts, tunnels, snippets) = try library()
        let r = Launcher.search("db", hosts: hosts, tunnels: tunnels, snippets: snippets)
        #expect(r.hosts == [hosts[0].id, hosts[1].id]) // prod-db-primary, staging-db
        // Túnel do host encontrado; o órfão (host apagado) não aparece.
        #expect(r.actions.first == .tunnel(tunnels[0].id))
        #expect(!r.actions.contains(.tunnel(tunnels[2].id)))
        // Nenhum snippet bate com "db": oferece o usado por último no primeiro host.
        #expect(r.actions.contains(.snippet(snippetID: snippets[0].id, hostID: hosts[0].id)))
        #expect(r.count == 4)
        withExtendedLifetime(h) {}
    }

    @Test func snippetPeloNomeESemVariavelPendente() throws {
        let (h, hosts, tunnels, snippets) = try library()
        let r = Launcher.search("disco", hosts: hosts, tunnels: tunnels, snippets: snippets)
        #expect(r.hosts.isEmpty) // nenhum host bate: sem host, sem snippet
        #expect(r.actions.isEmpty)
        let r2 = Launcher.search("prod", hosts: hosts, tunnels: tunnels, snippets: snippets)
        #expect(!r2.actions.contains { if case .snippet(let s, _) = $0 { s == snippets[1].id } else { false } })
        #expect(Launcher.search("", hosts: hosts, tunnels: tunnels, snippets: snippets).actions.isEmpty)
        withExtendedLifetime(h) {}
    }

    @Test func favoritosEProducao() throws {
        let (h, hosts, _, snippets) = try library()
        #expect(Launcher.favorites(hosts).map(\.alias) == ["homelab-pi", "prod-api-01"])
        #expect(!Launcher.runsImmediately(snippets[0], on: hosts[0])) // produção: vai só para o prompt
        #expect(Launcher.runsImmediately(snippets[0], on: hosts[3]))
        snippets[0].allowProductionWithoutWarning = true
        #expect(Launcher.runsImmediately(snippets[0], on: hosts[0]))
        snippets[0].requiresConfirmation = true
        #expect(!Launcher.runsImmediately(snippets[0], on: hosts[3]))
        withExtendedLifetime(h) {}
    }
}

/// Mantém um banco em memória vivo enquanto os registros são usados.
@MainActor
final class ModelContextHolder {
    let container = try! LibraryStore.makeContainer(inMemory: true)
    init() throws {}
}
