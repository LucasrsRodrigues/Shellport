import Foundation
import Testing
@testable import Storage

@Suite("Cofre de segredos")
struct VaultTests {
    @Test func memoriaGuardaLeAtualizaEApaga() throws {
        let vault = InMemoryVault()
        let ref = try vault.store(Data("s3nha".utf8), label: "prod", requireUserPresence: false)
        #expect(try vault.read(ref: ref, reason: "") == Data("s3nha".utf8))
        try vault.update(Data("nova".utf8), ref: ref)
        #expect(try vault.read(ref: ref, reason: "") == Data("nova".utf8))
        try vault.delete(ref: ref)
        #expect(throws: VaultError.notFound) { try vault.read(ref: ref, reason: "") }
    }

    @Test func presencaRecusadaBloqueiaLeitura() throws {
        let vault = InMemoryVault()
        vault.allowPresence = false
        let ref = try vault.store(Data("x".utf8), label: "prod", requireUserPresence: true)
        #expect(throws: VaultError.authenticationFailed) { try vault.read(ref: ref, reason: "") }
    }

    /// Keychain real, num serviço próprio de teste; a autenticação é simulada.
    @Test func keychainExigePresencaQuandoMarcado() throws {
        let denied = KeychainVault(service: "app.sshclient.dev.tests.\(UUID().uuidString)", authenticate: { _ in false })
        let ref = try denied.store(Data("segredo".utf8), label: "teste", requireUserPresence: true)
        defer { try? denied.delete(ref: ref) }
        #expect(throws: VaultError.authenticationFailed) { try denied.read(ref: ref, reason: "teste") }

        let allowed = KeychainVault(service: denied.service, authenticate: { _ in true })
        #expect(try allowed.read(ref: ref, reason: "teste") == Data("segredo".utf8))
        try allowed.update(Data("outro".utf8), ref: ref)
        #expect(try allowed.read(ref: ref, reason: "teste") == Data("outro".utf8))
        try allowed.delete(ref: ref)
        #expect(throws: VaultError.notFound) { try allowed.read(ref: ref, reason: "teste") }
    }

    @Test func enderecoOmitePorta22() {
        #expect(HostRecord(alias: "a", hostname: "h", user: "u").address == "u@h")
        #expect(HostRecord(alias: "a", hostname: "h", port: 2222, user: "u").address == "u@h:2222")
    }
}
