import Citadel
import Crypto
import Foundation
import NIOCore
import Testing
@testable import SSHKit

/// Sobe um ssh-agent isolado (socket em diretório temporário curto) para o teste.
final class TestAgent {
    let dir: URL
    let socket: String
    let process: Process

    init() throws {
        // sockaddr_un tem limite de ~104 bytes: usa /tmp direto, não o TMPDIR do Xcode.
        dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("p0t-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        socket = dir.appendingPathComponent("a").path
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        process.arguments = ["-D", "-a", socket]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: socket) { usleep(20_000) }
    }

    func add(_ keyPath: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-add")
        p.arguments = ["-q", keyPath]
        p.environment = ["SSH_AUTH_SOCK": socket]
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
    }

    deinit {
        process.terminate()
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("ssh-agent (fork do Citadel)", .serialized)
struct AgentTests {
    @Test func listaIdentidadesEAssinaEd25519() throws {
        let agent = try TestAgent()
        let path = try KeyLoaderTests.keygen(["-t", "ed25519", "-N", ""])
        try agent.add(path)

        let client = SSHAgentClient(socketPath: agent.socket)
        let ids = try client.identities()
        #expect(ids.count == 1)
        #expect(ids[0].keyType == "ssh-ed25519")
        #expect(ids[0].blob == KeyLoader.publicBlob(forPrivateKeyAt: path))

        // A assinatura do agent tem que verificar com a chave pública (32 bytes no fim do blob).
        let message = Data("dados de sessão".utf8)
        let (type, sig) = try client.sign(blob: ids[0].blob, data: message, flags: 0)
        #expect(type == "ssh-ed25519")
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: ids[0].blob.suffix(32))
        #expect(pub.isValidSignature(sig, for: message))
    }

    @Test func rsaPedeSHA2() throws {
        let agent = try TestAgent()
        try agent.add(try KeyLoaderTests.keygen(["-t", "rsa", "-b", "2048", "-N", ""]))
        let client = SSHAgentClient(socketPath: agent.socket)
        let id = try #require(try client.identities().first)
        #expect(try client.sign(blob: id.blob, data: Data("x".utf8), flags: SSHAgentClient.flagRSASHA512).type == "rsa-sha2-512")
        #expect(try client.sign(blob: id.blob, data: Data("x".utf8), flags: SSHAgentClient.flagRSASHA256).type == "rsa-sha2-256")
        #expect(id.privateKey(using: client) != nil)
    }

    @Test func agentVazioESocketInexistente() throws {
        let agent = try TestAgent()
        #expect(try SSHAgentClient(socketPath: agent.socket).identities().isEmpty)
        #expect(throws: SSHAgentError.self) { try SSHAgentClient(socketPath: "/tmp/nao-existe-\(UUID())").identities() }
    }
}
