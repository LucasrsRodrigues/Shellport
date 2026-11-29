import Foundation
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

/// Servidor falso: decide pela chave conhecida e pela senha, como um sshd faria.
final class FakeConnector: SSHConnector, @unchecked Sendable {
    let hostBlob: Data
    let acceptsKeys: Bool
    let password: String?
    private let lock = NSLock()
    private(set) var attempts: [ConnectOptions] = []

    init(hostBlob: Data = Data([1, 2, 3]), acceptsKeys: Bool, password: String? = nil) {
        self.hostBlob = hostBlob; self.acceptsKeys = acceptsKeys; self.password = password
    }

    var attemptCount: Int { lock.withLock { attempts.count } }

    func connect(chain: [ResolvedHost], knownHosts: KnownHosts, options: ConnectOptions) async throws -> (any SSHTransport, ConnectReport) {
        lock.withLock { attempts.append(options) }
        let target = chain[chain.count - 1]
        let status = knownHosts.check(host: target.hostname, port: target.port, keyType: "ssh-ed25519", keyBlob: hostBlob)
        let obs = HostKeyVerifier.Observation(host: target.hostname, port: target.port, keyType: "ssh-ed25519", keyBlob: hostBlob,
                                              fingerprint: KnownHosts.fingerprint(hostBlob), status: status)
        if status != .trusted {
            throw SSHConnectError.failed(host: target.alias, underlying: HostKeyVerifier.Rejected(observation: obs), report: ConnectReport())
        }
        let ok = acceptsKeys || (password != nil && options.password == password)
        guard ok else {
            throw SSHConnectError.failed(host: target.alias, underlying: FakeAuthError(), report: ConnectReport())
        }
        var report = ConnectReport()
        report.authAttempts = [acceptsKeys ? "agent:ssh-ed25519:teste ✓" : "password ✓"]
        return (FakeTransport(), report)
    }

    struct FakeAuthError: Error, CustomStringConvertible { var description: String { "allAuthenticationOptionsFailed" } }
}

final class FakeTransport: SSHTransport, @unchecked Sendable {
    func exec(_ command: String) async throws -> (output: Data, exitCode: Int) { (Data(), 0) }
    func execCountingBytes(_ command: String) async throws -> Int { 0 }
    func run(_ command: String, limit: Int) async throws -> CommandResult { CommandResult(output: Data("ok\n".utf8), exitCode: 0) }
    func listDirectory(_ path: String) async throws -> [RemoteEntry] { [] }
    func upload(_ data: Data, to path: String) async throws {}
    func download(_ path: String) async throws -> Data { Data() }
    func remove(_ path: String) async throws {}
    func openFileSystem() async throws -> any RemoteFileSystem { MemoryFileSystem.demo() }
    func openShell(cols: Int, rows: Int, term: String) -> ShellSession {
        let s = ShellSession()
        s.emit(Data("bem-vindo\r\n$ ".utf8))
        return s
    }
    func close() async {}
}

@MainActor
func waitFor(_ session: Session, timeout: Duration = .seconds(3), _ predicate: (Session.State) -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if predicate(session.state) { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return predicate(session.state)
}

@Suite("Sessões", .serialized)
@MainActor
struct SessionTests {
    let spec = HostSpec(hostID: UUID(), alias: "prod-api-01",
                        chain: [ResolvedHost(alias: "prod-api-01", hostname: "10.0.1.21", user: "deploy")], secretRef: nil)

    func tempKnownHosts(_ contents: String = "") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kh-\(UUID().uuidString)")
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test func hostNovoPedeConfiancaEGravaNoKnownHosts() async throws {
        let kh = try tempKnownHosts()
        defer { try? FileManager.default.removeItem(at: kh) }
        let manager = SessionManager(connector: FakeConnector(acceptsKeys: true), vault: InMemoryVault(), knownHostsURL: kh)
        var connectedHost: UUID?
        manager.onConnected = { connectedHost = $0 }

        let session = manager.open(spec)
        #expect(await waitFor(session) { if case .needsTrust = $0 { true } else { false } })
        session.trust(save: true)
        #expect(await waitFor(session) { $0 == .connected })
        #expect(connectedHost == spec.hostID)
        #expect(try String(contentsOf: kh, encoding: .utf8).contains("10.0.1.21 ssh-ed25519 AQID"))

        var it = session.output.makeAsyncIterator()
        let first = await it.next()
        #expect(first.map { String(decoding: $0, as: UTF8.self) }?.contains("bem-vindo") == true)
        session.close()
    }

    @Test func confiarSemSalvarNaoGrava() async throws {
        let kh = try tempKnownHosts()
        defer { try? FileManager.default.removeItem(at: kh) }
        let manager = SessionManager(connector: FakeConnector(acceptsKeys: true), vault: InMemoryVault(), knownHostsURL: kh)
        let session = manager.open(spec)
        #expect(await waitFor(session) { if case .needsTrust = $0 { true } else { false } })
        session.trust(save: false)
        #expect(await waitFor(session) { $0 == .connected })
        #expect(try String(contentsOf: kh, encoding: .utf8).isEmpty)
        // Outra sessão no mesmo host (⌘D/⌘T) não pergunta de novo.
        let second = manager.open(spec)
        #expect(await waitFor(second) { $0 == .connected })
        second.close()
        session.close()
    }

    @Test func chaveAlteradaBloqueia() async throws {
        let other = Data([9, 9, 9])
        let kh = try tempKnownHosts("10.0.1.21 ssh-ed25519 \(other.base64EncodedString())\n")
        defer { try? FileManager.default.removeItem(at: kh) }
        let manager = SessionManager(connector: FakeConnector(acceptsKeys: true), vault: InMemoryVault(), knownHostsURL: kh)
        let session = manager.open(spec)
        #expect(await waitFor(session) { if case .hostKeyChanged = $0 { true } else { false } })
        if case .hostKeyChanged(_, let expected) = session.state {
            #expect(expected == [KnownHosts.fingerprint(other)])
        }
        session.trust(save: true) // não faz nada nesse estado
        #expect(try String(contentsOf: kh, encoding: .utf8).components(separatedBy: "\n").filter { !$0.isEmpty }.count == 1)
        session.close()
    }

    @Test func chavesRecusadasPedemSenhaESalvamNoCofre() async throws {
        let blob = Data([1, 2, 3])
        let kh = try tempKnownHosts("10.0.1.21 ssh-ed25519 \(blob.base64EncodedString())\n")
        defer { try? FileManager.default.removeItem(at: kh) }
        let vault = InMemoryVault()
        let connector = FakeConnector(acceptsKeys: false, password: "s3nha")
        let manager = SessionManager(connector: connector, vault: vault, knownHostsURL: kh)
        var saved: (UUID, String)?
        manager.onSecretSaved = { saved = ($0, $1) }

        let session = manager.open(spec)
        #expect(await waitFor(session) { if case .needsPassword = $0 { true } else { false } })
        session.retry(password: "errada", save: false)
        #expect(await waitFor(session) { $0 == .needsPassword(reason: "Senha recusada.") })
        session.retry(password: "s3nha", save: true)
        #expect(await waitFor(session) { $0 == .connected })

        let (host, ref) = try #require(saved)
        #expect(host == spec.hostID)
        #expect(try vault.read(ref: ref, reason: "") == Data("s3nha".utf8))
        session.close()
    }

    @Test func senhaSalvaEhUsadaNaProximaConexao() async throws {
        let blob = Data([1, 2, 3])
        let kh = try tempKnownHosts("10.0.1.21 ssh-ed25519 \(blob.base64EncodedString())\n")
        defer { try? FileManager.default.removeItem(at: kh) }
        let vault = InMemoryVault()
        let ref = try vault.store(Data("s3nha".utf8), label: "x", requireUserPresence: true)
        let manager = SessionManager(connector: FakeConnector(acceptsKeys: false, password: "s3nha"), vault: vault, knownHostsURL: kh)
        let withSecret = HostSpec(hostID: spec.hostID, alias: spec.alias, chain: spec.chain, secretRef: ref)
        let session = manager.open(withSecret)
        #expect(await waitFor(session) { $0 == .connected })
        session.close()
        #expect(manager.sessions.isEmpty)
    }

    @Test func proxyJumpUsaBibliotecaAntesDoConfig() throws {
        let bastion = HostRecord(alias: "bastion", hostname: "b.acme.io", port: 2222, user: "ubuntu")
        let target = HostRecord(alias: "prod", hostname: "10.0.0.5", user: "deploy", proxyJump: ["bastion", "outro"])
        let config = SSHConfig(contents: "Host outro\n  HostName o.acme.io\n  User ops\nHost bastion\n  HostName errado")
        let s = HostSpec.make(for: target, library: [bastion, target], config: config)
        #expect(s.chain.map(\.hostname) == ["b.acme.io", "o.acme.io", "10.0.0.5"])
        #expect(s.chain[0].port == 2222)
        #expect(s.address == "deploy@10.0.0.5")
    }
}

/// Ponta a ponta com Citadel e um sshd de verdade. Só roda com:
///   E2E_SSH=user@host:porta  E2E_KEY=caminho/da/chave  E2E_KNOWN_HOSTS=arquivo
@Suite("Sessão real (E2E)", .enabled(if: ProcessInfo.processInfo.environment["E2E_SSH"] != nil))
@MainActor
struct SessionE2ETests {
    @Test func conectaAbreShellERoundTripDeComando() async throws {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let (user, rest) = (String(target.split(separator: "@")[0]), String(target.split(separator: "@")[1]))
        let parts = rest.split(separator: ":")
        let host = ResolvedHost(alias: "e2e", hostname: String(parts[0]), port: parts.count > 1 ? Int(parts[1])! : 22,
                                user: user, identityFiles: env["E2E_KEY"].map { [$0] } ?? [])
        let kh = URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"]))
        let manager = SessionManager(connector: CitadelConnector(), vault: InMemoryVault(), knownHostsURL: kh)
        let session = manager.open(HostSpec(hostID: UUID(), alias: "e2e", chain: [host], secretRef: nil))
        #expect(await waitFor(session, timeout: .seconds(10)) { $0 == .connected })
        #expect(session.report?.authAttempts.last?.hasSuffix("✓") == true)

        session.send(Data("echo marca-$((40+2))\n".utf8))
        var seen = ""
        let deadline = ContinuousClock.now + .seconds(10)
        for await chunk in session.output {
            seen += String(decoding: chunk, as: UTF8.self)
            if seen.contains("marca-42") || ContinuousClock.now > deadline { break }
        }
        #expect(seen.contains("marca-42"))
        session.close()
    }
}

/// SFTP real (Citadel + sftp-server do OpenSSH). Mesmas variáveis do teste E2E de sessão.
@Suite("SFTP real (E2E)", .enabled(if: ProcessInfo.processInfo.environment["E2E_SSH"] != nil))
@MainActor
struct FilesE2ETests {
    @Test func listaEnviaBaixaRenomeiaEApaga() async throws {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let user = String(target.split(separator: "@")[0])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        let host = ResolvedHost(alias: "e2e", hostname: String(parts[0]), port: parts.count > 1 ? Int(parts[1])! : 22,
                                user: user, identityFiles: env["E2E_KEY"].map { [$0] } ?? [])
        let manager = SessionManager(connector: CitadelConnector(), vault: InMemoryVault(),
                                     knownHostsURL: URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"])))
        let session = manager.open(HostSpec(hostID: UUID(), alias: "e2e", chain: [host], secretRef: nil))
        #expect(await waitFor(session, timeout: .seconds(10)) { $0 == .connected })
        let b = try #require(await session.openFiles())
        #expect(!b.path.isEmpty)

        let dirName = "sshclient-e2e-\(UUID().uuidString.prefix(6))"
        await b.makeDirectory(named: dirName)
        let remoteDir = RemotePath.join(b.path, dirName)
        await b.navigate(to: remoteDir)
        #expect(b.path == remoteDir)

        // 3 MB para passar por vários blocos de 128 KB.
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString).bin")
        var payload = Data(count: 3 * 1_048_576)
        payload.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        try payload.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        b.upload([local])
        #expect(await waitUntil(.seconds(10)) { b.transfers.last?.state == .done })
        #expect(await waitUntil { b.visibleEntries.contains { $0.name == local.lastPathComponent && $0.size == UInt64(payload.count) } })

        let downDir = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-down-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: downDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downDir) }
        let file = try #require(b.visibleEntries.first { $0.name == local.lastPathComponent })
        b.download(file, toDirectory: downDir)
        #expect(await waitUntil(.seconds(10)) { b.transfers.last?.state == .done })
        #expect(try Data(contentsOf: downDir.appendingPathComponent(local.lastPathComponent)) == payload)

        await b.rename(file, to: "renomeado.bin")
        let renamed = try #require(b.visibleEntries.first { $0.name == "renomeado.bin" })
        await b.delete(renamed)
        await b.goUp()
        let dir = try #require(b.visibleEntries.first { $0.name == dirName })
        await b.delete(dir)
        #expect(!b.visibleEntries.contains { $0.name == dirName })
        #expect(b.error == nil)
        session.close()
    }
}

/// Conexão real usando só uma chave guardada no "Keychain" do app (cofre em memória no teste).
@Suite("Chave do Keychain do app (E2E)", .enabled(if: ProcessInfo.processInfo.environment["E2E_SSH"] != nil))
@MainActor
struct KeychainKeyE2ETests {
    @Test func conectaComChaveDoCofreSemArquivoNemAgent() async throws {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let user = String(target.split(separator: "@")[0])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        let vault = InMemoryVault()
        let ref = try vault.store(Data(contentsOf: URL(fileURLWithPath: try #require(env["E2E_KEY"]))), label: "e2e", requireUserPresence: true)
        var spec = HostSpec(hostID: UUID(), alias: "e2e",
                            chain: [ResolvedHost(alias: "e2e", hostname: String(parts[0]), port: parts.count > 1 ? Int(parts[1])! : 22, user: user)],
                            secretRef: nil)
        spec.keychainKeys = [.init(name: "e2e", secretRef: ref)]
        spec.identitiesOnly = true
        let manager = SessionManager(connector: CitadelConnector(), vault: vault, knownHostsURL: URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"])))
        let session = manager.open(spec)
        #expect(await waitFor(session, timeout: .seconds(10)) { $0 == .connected })
        #expect(session.report?.authAttempts == ["keychain:ssh-ed25519:e2e ✓"])
        session.close()
    }
}

/// Critério da onda 7: um comando em 3 hosts de verdade (o mesmo sshd, três entradas) e a saída de cada um.
@Suite("Snippets em vários hosts (E2E)", .enabled(if: ProcessInfo.processInfo.environment["E2E_SSH"] != nil))
@MainActor
struct BatchE2ETests {
    @Test func tresHostsComSaidaECodigoDeSaida() async throws {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let user = String(target.split(separator: "@")[0])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        func spec(_ alias: String) -> HostSpec {
            HostSpec(hostID: UUID(), alias: alias,
                     chain: [ResolvedHost(alias: alias, hostname: String(parts[0]), port: parts.count > 1 ? Int(parts[1])! : 22, user: user, identityFiles: env["E2E_KEY"].map { [$0] } ?? [])],
                     secretRef: nil)
        }
        let manager = SessionManager(connector: CitadelConnector(), vault: InMemoryVault(), knownHostsURL: URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"])))
        let command = SnippetTemplate.render("echo {{msg}}; uname -s", values: ["msg": "marca-42"]).text
        let run = BatchRun(title: "e2e", command: command, specs: [spec("um"), spec("dois"), spec("tres")], mode: .parallel, manager: manager)
        run.start()
        #expect(await waitUntil(.seconds(15)) { !run.isRunning && run.successCount == 3 })
        for r in run.results { #expect(r.output.contains("marca-42") && r.output.contains("Darwin")) }

        let failing = BatchRun(title: "falha", command: "echo antes; exit 3", specs: [spec("um")], mode: .parallel, manager: manager)
        failing.start()
        #expect(await waitUntil(.seconds(10)) { !failing.isRunning })
        #expect(failing.results[0].state == .failed(exitCode: 3))
        #expect(failing.results[0].output.contains("antes")) // saída do comando que falhou é mantida
    }
}
