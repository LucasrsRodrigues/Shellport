import Foundation
import Testing
@testable import SSHKit

@Suite("Gerador de chaves")
struct KeyGeneratorTests {
    /// Grava num arquivo temporário (600) e pergunta ao ssh-keygen qual é a chave pública.
    func sshKeygenPublic(_ pem: String, passphrase: String = "") throws -> (status: Int32, out: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("k")
        try pem.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-y", "-P", passphrase, "-f", file.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        return (p.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    @Test(arguments: KeyGenerator.Kind.allCases)
    func sshKeygenLeOQueGeramos(kind: KeyGenerator.Kind) throws {
        let g = try KeyGenerator.generate(kind, comment: "teste@mac")
        #expect(g.publicKeyLine.hasPrefix(kind.sshType + " "))
        let r = try sshKeygenPublic(g.privateKey)
        #expect(r.status == 0)
        // ssh-keygen -y devolve "tipo base64 comentário": o blob tem que bater.
        #expect(r.out.split(separator: " ").prefix(2).joined(separator: " ") == "\(kind.sshType) \(g.publicBlob.base64EncodedString())")

        // O app carrega a chave e confere o tipo e o fingerprint.
        let info = try #require(KeyLoader.inspect(text: g.privateKey))
        #expect(info.type == kind.sshType && info.fingerprint == g.fingerprint && !info.encrypted)
        #expect(throws: Never.self) { _ = try KeyLoader.load(text: g.privateKey, label: "nova", passphrase: { _ in nil }) }
    }

    @Test(arguments: KeyGenerator.Kind.allCases)
    func comPassphraseSoAbreComElaCerta(kind: KeyGenerator.Kind) throws {
        let g = try KeyGenerator.generate(kind, comment: "c")
        let locked = try KeyGenerator.reencode(g, passphrase: "cavalo correto")
        #expect(locked.count > 0 && locked != g.privateKey)
        #expect(KeyLoader.inspect(text: locked)?.encrypted == true)
        #expect(try sshKeygenPublic(locked, passphrase: "cavalo correto").status == 0)
        #expect(try sshKeygenPublic(locked, passphrase: "errada").status != 0)
        if kind != .ecdsaP256 { // ECDSA cifrada o app não lê (Citadel 0.12); só o arquivo em ~/.ssh usa passphrase
            #expect(throws: Never.self) { _ = try KeyLoader.load(text: locked, label: "x", passphrase: { _ in "cavalo correto" }) }
        }
    }

    @Test func mpintEDER() {
        var w = SSHWire(); w.mpint(Data([0x00, 0x00, 0x80, 0x01]))
        #expect(w.data == Data([0, 0, 0, 3, 0x00, 0x80, 0x01])) // tira zeros, põe um por causa do bit alto
        #expect(DER.integers(inSequence: Data([0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x05])) == [Data([0]), Data([5])])
    }
}
