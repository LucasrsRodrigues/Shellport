import Foundation
import SwiftData
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

func keygen(_ args: [String]) throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("k-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appendingPathComponent("id_teste").path
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    p.arguments = ["-q", "-f", path, "-C", "eu@mac"] + args
    try p.run(); p.waitUntilExit()
    return path
}

@Suite("Chaves no Keychain do app")
@MainActor
struct KeyLibraryTests {
    @Test func inspecionaChaveComPassphraseSemPedirSenha() throws {
        let path = try keygen(["-t", "ed25519", "-N", "segredo"])
        let info = try #require(KeyLoader.inspect(text: String(contentsOfFile: path, encoding: .utf8)))
        #expect(info.encrypted)
        #expect(info.type == "ssh-ed25519")
        let pub = try String(contentsOfFile: path + ".pub", encoding: .utf8).split(separator: " ")
        #expect(info.publicBlob == Data(base64Encoded: String(pub[1])))
    }

    @Test func importaParaOCofreSemDuplicarEApagaDosHosts() throws {
        let container = try LibraryStore.makeContainer(inMemory: true)
        let ctx = container.mainContext
        let vault = InMemoryVault()
        let path = try keygen(["-t", "ed25519", "-N", ""])

        let key = try KeyLibrary.importKey(at: path, requireUserPresence: true, vault: vault, into: ctx)
        #expect(key.name == "id_teste")
        #expect(key.publicKey.hasSuffix(" eu@mac"))
        #expect(try String(data: vault.read(ref: key.secretRef, reason: ""), encoding: .utf8)?.contains("OPENSSH PRIVATE KEY") == true)
        #expect(throws: KeyLibrary.ImportError.alreadyImported("id_teste")) {
            try KeyLibrary.importKey(at: path, requireUserPresence: true, vault: vault, into: ctx)
        }
        #expect(KeyLibrary.notImported([.init(path: path, type: "ssh-ed25519")], imported: [key.fingerprint]).isEmpty)

        let host = HostRecord(alias: "h", hostname: "x", user: "u", identityFiles: [key.identityReference])
        ctx.insert(host)
        #expect(KeyLibrary.usage(of: key, hosts: [host]) == 1)
        try KeyLibrary.delete(key, vault: vault, context: ctx)
        #expect(host.identityFiles.isEmpty)
        #expect(throws: VaultError.notFound) { try vault.read(ref: "x", reason: "") }
    }

    @Test func specSeparaChavesDoKeychainDosArquivos() throws {
        let key = KeyRecord(name: "prod", keyType: "ssh-ed25519", fingerprint: "SHA256:x", publicKey: "", hasPassphrase: false,
                            requiresUserPresence: true, secretRef: "ref-1", originPath: nil)
        let host = HostRecord(alias: "h", hostname: "x", user: "u", identityFiles: [key.identityReference, "/Users/eu/.ssh/id_rsa"])
        host.auth = .key
        let spec = HostSpec.make(for: host, library: [host], config: nil, keys: [key])
        #expect(spec.keychainKeys == [.init(name: "prod", secretRef: "ref-1")])
        #expect(spec.target.identityFiles == ["/Users/eu/.ssh/id_rsa"])
        #expect(spec.identitiesOnly)
    }

    @Test func exportaNoFormatoDoSshConfig() {
        let g = GroupRecord(name: "Produção")
        let a = HostRecord(alias: "prod-api", hostname: "10.0.1.21", port: 2222, user: "deploy", identityFiles: ["/Users/eu/.ssh/deploy"], proxyJump: ["bastion"])
        a.group = g; a.auth = .key
        let b = HostRecord(alias: "bastion", hostname: "b.acme.io", user: "ubuntu")
        let text = ConfigExporter.render([a, b])
        #expect(text.contains("Host prod-api\n    HostName 10.0.1.21\n    User deploy\n    Port 2222\n"))
        #expect(text.contains("IdentitiesOnly yes"))
        #expect(text.contains("ProxyJump bastion"))
        #expect(text.contains("Host bastion\n    HostName b.acme.io\n    User ubuntu\n"))
        #expect(!text.contains("Port 22\n"))
        // O resultado volta a ser lido pelo nosso parser igual.
        let parsed = SSHConfig(contents: text).resolve("prod-api")
        #expect(parsed.port == 2222 && parsed.proxyJump == ["bastion"] && parsed.user == "deploy")
    }
}

@Suite("Touch ID e bloqueio")
struct PresenceTests {
    @Test func umaVezPorSessaoPedeSoUmaVezAteEsquecer() throws {
        final class Counter: @unchecked Sendable { var n = 0 }
        let c = Counter()
        let vault = SessionPresenceVault(service: "app.sshclient.dev.tests.\(UUID().uuidString)", oncePerAppSession: true) { _ in c.n += 1; return true }
        let ref = try vault.store(Data("s".utf8), label: "t", requireUserPresence: true)
        defer { try? vault.delete(ref: ref) }
        _ = try vault.read(ref: ref, reason: "")
        _ = try vault.read(ref: ref, reason: "")
        #expect(c.n == 1)
        vault.forget()
        _ = try vault.read(ref: ref, reason: "")
        #expect(c.n == 2)
        vault.oncePerAppSession = false
        _ = try vault.read(ref: ref, reason: "")
        _ = try vault.read(ref: ref, reason: "")
        #expect(c.n == 4)
    }
}
