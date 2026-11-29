import Crypto
import Foundation
import Testing
@testable import SSHKit

@Suite("ssh_config")
struct SSHConfigTests {
    let config = SSHConfig(contents: """
    # comentário
    User padrao
    Host prod-*  !prod-legacy
      User deploy
      IdentityFile ~/.ssh/deploy
    Host prod-api-01
      HostName 10.0.1.21
      Port 2222
      ProxyJump bastion
      IdentityFile ~/.ssh/extra
    Host bastion
      HostName bastion.acme.io
      User ubuntu
    Host *
      User ignorado
      IdentityFile ~/.ssh/id_ed25519
    """)

    @Test func primeiroValorVence() {
        let h = config.resolve("prod-api-01")
        #expect(h.hostname == "10.0.1.21")
        #expect(h.port == 2222)
        #expect(h.user == "padrao") // opção global antes do primeiro Host vence, como no OpenSSH
        #expect(h.proxyJump == ["bastion"])
    }

    @Test func usuarioPadraoQuandoConfigNaoDefine() {
        let c = SSHConfig(contents: "Host github.com\n  IdentityFile ~/.ssh/gh")
        let h = c.resolve("github.com", defaultUser: "lucas")
        #expect(h.user == "lucas")
        #expect(h.userIsDefault)
        #expect(config.resolve("bastion").userIsDefault == false)
    }

    @Test func identityFileAcumulaNaOrdem() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(config.resolve("prod-api-01").identityFiles == ["\(home)/.ssh/deploy", "\(home)/.ssh/extra", "\(home)/.ssh/id_ed25519"])
    }

    @Test func negacaoExclui() {
        #expect(SSHConfig.matches("prod-legacy", patterns: ["prod-*", "!prod-legacy"]) == false)
        #expect(SSHConfig.matches("prod-x", patterns: ["prod-*", "!prod-legacy"]))
    }

    @Test func aliasesSemCuringa() {
        #expect(config.aliases == ["prod-api-01", "bastion"])
    }
}

@Suite("known_hosts")
struct KnownHostsTests {
    let blob = Data((0..<51).map { UInt8($0) })
    let other = Data((0..<51).map { UInt8(255 - $0) })

    @Test func portaNaoPadraoUsaColchetesLiterais() {
        let kh = KnownHosts(contents: "[127.0.0.1]:2222 ssh-ed25519 \(blob.base64EncodedString())")
        #expect(kh.check(host: "127.0.0.1", port: 2222, keyType: "ssh-ed25519", keyBlob: blob) == .trusted)
        #expect(kh.check(host: "127.0.0.1", port: 22, keyType: "ssh-ed25519", keyBlob: blob) == .unknown)
    }

    @Test func chaveDiferenteEhMismatch() {
        let kh = KnownHosts(contents: "host.io,10.0.0.1 ssh-ed25519 \(blob.base64EncodedString())")
        guard case .mismatch(let expected) = kh.check(host: "host.io", port: 22, keyType: "ssh-ed25519", keyBlob: other) else {
            Issue.record("esperava mismatch"); return
        }
        #expect(expected == [KnownHosts.fingerprint(blob)])
        // Outro tipo de chave para o mesmo host não é "mudou", é desconhecido (como no OpenSSH).
        #expect(kh.check(host: "host.io", port: 22, keyType: "ecdsa-sha2-nistp256", keyBlob: other) == .unknown)
    }

    @Test func entradaComHash() {
        let salt = Data((0..<20).map { UInt8($0 * 3) })
        let mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: Data("secret.host".utf8), using: SymmetricKey(data: salt)))
        let line = "|1|\(salt.base64EncodedString())|\(mac.base64EncodedString()) ssh-ed25519 \(blob.base64EncodedString())"
        let kh = KnownHosts(contents: line)
        #expect(kh.check(host: "secret.host", port: 22, keyType: "ssh-ed25519", keyBlob: blob) == .trusted)
        #expect(kh.check(host: "outro.host", port: 22, keyType: "ssh-ed25519", keyBlob: blob) == .unknown)
    }

    @Test func revogadaNuncaConfia() {
        let kh = KnownHosts(contents: "@revoked * ssh-ed25519 \(blob.base64EncodedString())\nhost.io ssh-ed25519 \(blob.base64EncodedString())")
        #expect(kh.check(host: "host.io", port: 22, keyType: "ssh-ed25519", keyBlob: blob) == .mismatch(expected: []))
    }

    @Test func fingerprintNoFormatoDoSshKeygen() {
        #expect(KnownHosts.fingerprint(Data("abc".utf8)) == "SHA256:ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0")
    }
}

@Suite("chaves OpenSSH")
struct KeyLoaderTests {
    static func keygen(_ args: [String]) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phase0-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("key").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-q", "-f", path, "-C", "test"] + args
        try p.run(); p.waitUntilExit()
        return path
    }

    @Test(arguments: [
        (["-t", "ed25519", "-N", ""], "ssh-ed25519"),
        (["-t", "ecdsa", "-b", "256", "-N", ""], "ecdsa-sha2-nistp256"),
        (["-t", "rsa", "-b", "2048", "-N", ""], "rsa-sha2-512"),
    ])
    func carregaSemPassphrase(args: [String], kind: String) throws {
        let key = try KeyLoader.load(path: Self.keygen(args)) { _ in nil }
        #expect(key.kind == kind)
        // Só RSA tem reserva "ssh-rsa" (SHA-1) para servidores antigos.
        #expect((key.legacyFallback != nil) == (kind == "rsa-sha2-512"))
    }

    @Test func ed25519ComPassphrase() throws {
        let path = try Self.keygen(["-t", "ed25519", "-N", "segredo"])
        #expect(throws: KeyLoadError.needsPassphrase(path)) { try KeyLoader.load(path: path) { _ in nil } }
        let key = try KeyLoader.load(path: path) { _ in "segredo" }
        #expect(key.kind == "ssh-ed25519")
    }

    @Test func pemAntigoExplicaComoConverter() throws {
        let path = try Self.keygen(["-t", "rsa", "-b", "2048", "-N", "", "-m", "PEM"])
        #expect {
            try KeyLoader.load(path: path) { _ in nil }
        } throws: { error in
            "\(error)".contains("ssh-keygen -p")
        }
    }
}

@Suite("known_hosts: gravar")
struct KnownHostsWriteTests {
    @Test func acrescentaSemGrudarNaUltimaLinha() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("old.host ssh-ed25519 AAAA".utf8).write(to: url) // sem \n no fim
        let blob = Data((0..<51).map { UInt8($0) })
        try KnownHosts.append(host: "10.0.0.5", port: 2222, keyType: "ssh-ed25519", keyBlob: blob, to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 2)
        let kh = KnownHosts(contents: text)
        #expect(kh.check(host: "10.0.0.5", port: 2222, keyType: "ssh-ed25519", keyBlob: blob) == .trusted)
    }

    @Test func criaArquivoNovoComPermissao600() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("khd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("known_hosts")
        try KnownHosts.append(host: "h", port: 22, keyType: "ssh-ed25519", keyBlob: Data([1, 2, 3]), to: url)
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    @Test func adicionarEmMemoriaNaoGrava() {
        let kh = KnownHosts(contents: "").adding(host: "h", port: 22, keyType: "ssh-ed25519", keyBlob: Data([9]))
        #expect(kh.check(host: "h", port: 22, keyType: "ssh-ed25519", keyBlob: Data([9])) == .trusted)
    }
}
