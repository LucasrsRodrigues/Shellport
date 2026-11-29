import Foundation
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

@Suite("Túneis: regras")
struct TunnelRuleTests {
    @Test func socksSaudacaoEPedido() {
        #expect(SOCKS5.parseGreeting([5]) == .needMore)
        #expect(SOCKS5.parseGreeting([5, 2, 0x02]) == .needMore)
        #expect(SOCKS5.parseGreeting([5, 2, 0x02, 0x00]) == .ok(consumed: 4, noAuth: true))
        #expect(SOCKS5.parseGreeting([5, 1, 0x02]) == .ok(consumed: 3, noAuth: false))
        #expect(SOCKS5.parseGreeting([4, 1]) == .invalid)

        let domain: [UInt8] = [5, 1, 0, 3, 9] + Array("db.intern".utf8) + [0x15, 0x38]
        #expect(SOCKS5.parseRequest(domain) == .connect(host: "db.intern", port: 5432, consumed: domain.count))
        #expect(SOCKS5.parseRequest(Array(domain.dropLast())) == .needMore)
        #expect(SOCKS5.parseRequest([5, 1, 0, 1, 10, 0, 2, 10, 0x1F, 0x90, 0xAA]) == .connect(host: "10.0.2.10", port: 8080, consumed: 10))
        let v6: [UInt8] = [5, 1, 0, 4] + [UInt8](repeating: 0, count: 15) + [1] + [0, 80]
        #expect(SOCKS5.parseRequest(v6) == .connect(host: "0:0:0:0:0:0:0:1", port: 80, consumed: 22))
        #expect(SOCKS5.parseRequest([5, 2, 0, 1, 1, 2, 3, 4, 0, 80]) == .unsupported(SOCKS5.commandNotSupported)) // BIND
        #expect(SOCKS5.parseRequest([5, 1, 0, 9, 0]) == .unsupported(SOCKS5.addressNotSupported))
    }

    @Test func destinoEValidacao() {
        #expect(TunnelDefinition.parseDestination("10.0.2.10:5432")! == ("10.0.2.10", 5432))
        #expect(TunnelDefinition.parseDestination(" grafana.internal:3000 ")! == ("grafana.internal", 3000))
        #expect(TunnelDefinition.parseDestination("[::1]:8080")! == ("::1", 8080))
        #expect(TunnelDefinition.parseDestination("::1:8080") == nil)
        #expect(TunnelDefinition.parseDestination("semporta") == nil)

        var d = TunnelDefinition(name: "pg", hostID: UUID(), kind: .local, listenPort: 5433, targetHost: "10.0.2.10", targetPort: 5432)
        #expect(d.problems.isEmpty)
        #expect(d.summary(hostAlias: "db") == "localhost:5433 → 10.0.2.10:5432")
        #expect(d.forwardSpec.listenHost == "127.0.0.1")
        d.localhostOnly = false
        #expect(d.forwardSpec.listenHost == "0.0.0.0")
        d.listenPort = 70000
        #expect(d.problems.count == 1)
        d.kind = .dynamic; d.listenPort = 1080; d.targetHost = ""
        #expect(d.problems.isEmpty) // dinâmico não tem destino
        d.kind = .remote; d.localhostOnly = true; d.targetHost = "localhost"; d.targetPort = 3000; d.listenPort = 9000
        #expect(d.forwardSpec.listenHost == "localhost")
        #expect(d.summary(hostAlias: "api") == "api:9000 → localhost:3000")
    }

    @Test func registroViraDefinicao() {
        let h = UUID()
        let r = TunnelRecord(name: "socks", hostID: h, kind: "dynamic", listenPort: 1080)
        r.keepInBackground = true
        let d = TunnelDefinition(r)
        #expect(d.kind == .dynamic && d.hostID == h && d.keepInBackground && d.openWithSession && d.localhostOnly)
    }
}

// MARK: - Gerenciador com servidor falso

final class FakeForward: ActiveForward, @unchecked Sendable {
    let boundPort: Int
    var stopped = false
    init(port: Int) { boundPort = port }
    func stop() async { stopped = true }
}

final class TunnelFakeTransport: SSHTransport, @unchecked Sendable {
    var emit: (@Sendable (ForwardEvent) -> Void)?
    var disconnect: (@Sendable () -> Void)?
    var lastForward: FakeForward?
    var closed = false
    func forward(_ spec: ForwardSpec, onEvent: @escaping @Sendable (ForwardEvent) -> Void) async throws -> any ActiveForward {
        if spec.listenPort == 1 { throw ForwardError.portInUse(1) }
        emit = onEvent
        let f = FakeForward(port: spec.listenPort)
        lastForward = f
        return f
    }
    func onDisconnect(_ handler: @escaping @Sendable () -> Void) { disconnect = handler }
    func run(_ command: String, limit: Int) async throws -> CommandResult { CommandResult(output: Data(), exitCode: 0) }
    func exec(_ command: String) async throws -> (output: Data, exitCode: Int) { (Data(), 0) }
    func execCountingBytes(_ command: String) async throws -> Int { 0 }
    func listDirectory(_ path: String) async throws -> [RemoteEntry] { [] }
    func upload(_ data: Data, to path: String) async throws {}
    func download(_ path: String) async throws -> Data { Data() }
    func remove(_ path: String) async throws {}
    func openFileSystem() async throws -> any RemoteFileSystem { MemoryFileSystem() }
    func openShell(cols: Int, rows: Int, term: String) -> ShellSession { ShellSession.demo(text: "") }
    func close() async { closed = true }
}

final class TunnelFakeConnector: SSHConnector, @unchecked Sendable {
    var transports: [TunnelFakeTransport] = []
    func connect(chain: [ResolvedHost], knownHosts: KnownHosts, options: ConnectOptions) async throws -> (any SSHTransport, ConnectReport) {
        if chain.last?.hostname == "nao-confiado" {
            let obs = HostKeyVerifier.Observation(host: "nao-confiado", port: 22, keyType: "ssh-ed25519", keyBlob: Data([1]), fingerprint: "SHA256:x", status: .unknown)
            throw SSHConnectError.failed(host: "x", underlying: HostKeyVerifier.Rejected(observation: obs), report: ConnectReport())
        }
        let t = TunnelFakeTransport()
        transports.append(t)
        return (t, ConnectReport())
    }
}

@Suite("Túneis: ligar e desligar", .serialized)
@MainActor
struct TunnelManagerTests {
    let hostID = UUID()
    func spec(_ hostname: String = "db") -> HostSpec {
        HostSpec(hostID: hostID, alias: "db", chain: [ResolvedHost(alias: "db", hostname: hostname, user: "u")], secretRef: nil)
    }
    func make(_ c: TunnelFakeConnector) -> TunnelManager {
        TunnelManager(manager: SessionManager(connector: c, vault: InMemoryVault(), knownHostsURL: URL(fileURLWithPath: "/dev/null")))
    }

    @Test func ligaContaConexoesEDesliga() async {
        let c = TunnelFakeConnector()
        let m = make(c)
        let d = TunnelDefinition(name: "pg", hostID: hostID, kind: .local, listenPort: 5433, targetHost: "10.0.2.10", targetPort: 5432)
        m.start(d, spec: spec())
        #expect(m.state(d.id) == .starting)
        #expect(await waitUntil { m.state(d.id) == .active(connections: 0) })
        let t = c.transports[0]
        t.emit?(.opened); t.emit?(.opened); t.emit?(.closed)
        #expect(await waitUntil { m.state(d.id) == .active(connections: 1) })
        t.emit?(.failed("não abriu 10.0.2.10:5432 pelo servidor"))
        #expect(await waitUntil { m.lastIssue[d.id] != nil })
        #expect(m.state(d.id) == .active(connections: 1)) // problema numa conexão não derruba o túnel

        m.stop(d.id)
        #expect(m.state(d.id) == .stopped)
        #expect(await waitUntil { t.closed && t.lastForward?.stopped == true })
    }

    @Test func erroDeConexaoEDePorta() async {
        let c = TunnelFakeConnector()
        let m = make(c)
        let a = TunnelDefinition(name: "a", hostID: hostID, kind: .dynamic, listenPort: 1080)
        m.start(a, spec: spec("nao-confiado"))
        #expect(await waitUntil { if case .failed = m.state(a.id) { true } else { false } })
        guard case .failed(let msg) = m.state(a.id) else { return }
        #expect(msg.contains("ainda não confiado"))

        let b = TunnelDefinition(name: "b", hostID: hostID, kind: .local, listenPort: 1, targetHost: "x", targetPort: 1)
        m.start(b, spec: spec())
        #expect(await waitUntil { m.state(b.id) == .failed("a porta 1 já está em uso no Mac") })
        #expect(await waitUntil { c.transports.last?.closed == true }) // não deixa a conexão sobrando
    }

    @Test func conexaoCaiViraFalha() async {
        let c = TunnelFakeConnector()
        let m = make(c)
        let d = TunnelDefinition(name: "pg", hostID: hostID, kind: .local, listenPort: 5433, targetHost: "h", targetPort: 5432)
        m.start(d, spec: spec())
        #expect(await waitUntil { m.state(d.id) == .active(connections: 0) })
        c.transports[0].disconnect?()
        #expect(await waitUntil { m.state(d.id) == .failed("a conexão com o servidor caiu") })
    }

    @Test func acompanhaAsSessoesDoHost() async {
        let c = TunnelFakeConnector()
        let m = make(c)
        let auto = TunnelDefinition(name: "auto", hostID: hostID, kind: .local, listenPort: 5433, targetHost: "h", targetPort: 1)
        let fica = TunnelDefinition(name: "fica", hostID: hostID, kind: .dynamic, listenPort: 1080, keepInBackground: true)
        let manual = TunnelDefinition(name: "manual", hostID: hostID, kind: .local, listenPort: 8080, targetHost: "h", targetPort: 2, openWithSession: false)
        let outro = TunnelDefinition(name: "outro", hostID: UUID(), kind: .local, listenPort: 9000, targetHost: "h", targetPort: 3)
        let all = [auto, fica, manual, outro]

        m.sessionsChanged(hostID: hostID, openCount: 1, definitions: all) { spec() }
        #expect(m.state(auto.id).isOn && m.state(fica.id).isOn)
        #expect(!m.state(manual.id).isOn && !m.state(outro.id).isOn)
        #expect(await waitUntil { m.activeCount == 2 && m.states.values.allSatisfy { $0 != .starting } })

        m.start(manual, spec: spec()) // ligado à mão: não é da sessão
        m.sessionsChanged(hostID: hostID, openCount: 0, definitions: all) { nil }
        #expect(m.state(auto.id) == .stopped)
        #expect(m.state(fica.id).isOn)   // segundo plano
        #expect(m.state(manual.id).isOn) // ligado à mão continua
    }
}

// MARK: - E2E (sshd de teste)

/// Servidor TCP de mentira no Mac: responde "pong:" + o que recebeu, depois do EOF do cliente
/// (prova que o meio-fechamento atravessa o túnel).
final class EchoServer: @unchecked Sendable {
    let port: Int
    private let fd: Int32

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: 0,
                               sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 16)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        self.fd = fd
        port = Int(UInt16(bigEndian: addr.sin_port))
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                Thread.detachNewThread {
                    var got = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let n = read(c, &buf, buf.count)
                        if n <= 0 { break }
                        got.append(contentsOf: buf[0..<n])
                    }
                    let reply = Array("pong:".utf8) + got
                    _ = reply.withUnsafeBytes { write(c, $0.baseAddress, reply.count) }
                    close(c)
                }
            }
        }
    }

    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }

    static func freePort() -> Int {
        let s = try! EchoServer(); let p = s.port; s.stop(); return p
    }
}

/// Cliente TCP bloqueante: conecta, manda, fecha a escrita e lê até o fim.
enum TCPClient {
    static func connect(_ port: Int) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: UInt16(port).bigEndian,
                               sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 { close(fd); return nil }
        return fd
    }

    static func send(_ fd: Int32, _ bytes: [UInt8]) { _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, bytes.count) } }

    static func read(_ fd: Int32, exactly n: Int) -> [UInt8] {
        var out: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: n)
        while out.count < n {
            let k = Darwin.read(fd, &buf, n - out.count)
            if k <= 0 { break }
            out += buf[0..<k]
        }
        return out
    }

    static func finish(_ fd: Int32, _ payload: String) -> String {
        send(fd, Array(payload.utf8))
        shutdown(fd, SHUT_WR)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let k = Darwin.read(fd, &buf, buf.count)
            if k <= 0 { break }
            out.append(contentsOf: buf[0..<k])
        }
        close(fd)
        return String(decoding: out, as: UTF8.self)
    }

    static func roundTrip(port: Int, _ payload: String) async -> String? {
        await Task.detached {
            guard let fd = connect(port) else { return nil }
            return finish(fd, payload)
        }.value
    }

    static func socksRoundTrip(proxy: Int, host: String, port: Int, _ payload: String) async -> String? {
        await Task.detached {
            guard let fd = connect(proxy) else { return nil }
            send(fd, [5, 1, 0])
            guard read(fd, exactly: 2) == [5, 0] else { close(fd); return nil }
            send(fd, [5, 1, 0, 3, UInt8(host.utf8.count)] + Array(host.utf8) + [UInt8(port >> 8), UInt8(port & 0xFF)])
            guard read(fd, exactly: 10).prefix(2) == [5, 0] else { close(fd); return nil }
            return finish(fd, payload)
        }.value
    }
}

@Suite("Túneis reais (E2E)", .serialized, .enabled(if: ProcessInfo.processInfo.environment["E2E_SSH"] != nil))
@MainActor
struct TunnelE2ETests {
    func setup() throws -> (TunnelManager, HostSpec) {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let user = String(target.split(separator: "@")[0])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        let host = ResolvedHost(alias: "e2e", hostname: String(parts[0]), port: parts.count > 1 ? Int(parts[1])! : 22,
                                user: user, identityFiles: env["E2E_KEY"].map { [$0] } ?? [])
        let manager = SessionManager(connector: CitadelConnector(), vault: InMemoryVault(),
                                     knownHostsURL: URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"])))
        return (TunnelManager(manager: manager), HostSpec(hostID: UUID(), alias: "e2e", chain: [host], secretRef: nil))
    }

    /// Critério da onda 8, com um serviço de mentira no lugar do Postgres: localhost:porta → servidor → serviço.
    @Test func localLevaAoServicoAtrasDoServidor() async throws {
        let (m, spec) = try setup()
        let service = try EchoServer()
        defer { service.stop() }
        let port = EchoServer.freePort()
        let d = TunnelDefinition(name: "pg", hostID: spec.hostID, kind: .local, listenPort: port, targetHost: "127.0.0.1", targetPort: service.port)
        m.start(d, spec: spec)
        #expect(await waitUntil(.seconds(10)) { m.state(d.id) == .active(connections: 0) })

        let r1 = await TCPClient.roundTrip(port: port, "SELECT 1")
        let big = String(repeating: "x", count: 300_000)
        let r2 = await TCPClient.roundTrip(port: port, big)
        #expect(r1 == "pong:SELECT 1")
        #expect(r2 == "pong:" + big) // 300 KB nos dois sentidos, nada perdido
        #expect(await waitUntil { m.state(d.id) == .active(connections: 0) }) // as duas fecharam

        // Porta ocupada no Mac: erro claro.
        let d2 = TunnelDefinition(name: "dup", hostID: spec.hostID, kind: .local, listenPort: port, targetHost: "127.0.0.1", targetPort: 1)
        m.start(d2, spec: spec)
        #expect(await waitUntil(.seconds(10)) { m.state(d2.id) == .failed("a porta \(port) já está em uso no Mac") })

        m.stop(d.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await TCPClient.roundTrip(port: port, "x") == nil) // parou de escutar
    }

    @Test func dinamicoSOCKS5() async throws {
        let (m, spec) = try setup()
        let service = try EchoServer()
        defer { service.stop() }
        let port = EchoServer.freePort()
        let d = TunnelDefinition(name: "socks", hostID: spec.hostID, kind: .dynamic, listenPort: port)
        m.start(d, spec: spec)
        #expect(await waitUntil(.seconds(10)) { m.state(d.id) == .active(connections: 0) })
        #expect(await TCPClient.socksRoundTrip(proxy: port, host: "localhost", port: service.port, "GET /") == "pong:GET /")
        // Destino fechado: SOCKS responde erro, túnel continua.
        #expect(await TCPClient.socksRoundTrip(proxy: port, host: "127.0.0.1", port: EchoServer.freePort(), "x") == nil)
        #expect(await waitUntil { m.lastIssue[d.id] != nil })
        #expect(await TCPClient.socksRoundTrip(proxy: port, host: "127.0.0.1", port: service.port, "de novo") == "pong:de novo")
        m.stop(d.id)
    }

    @Test func remotoTrazOServidorAteOMac() async throws {
        let (m, spec) = try setup()
        let local = try EchoServer() // "app no Mac" que o servidor vai alcançar
        defer { local.stop() }
        let remotePort = EchoServer.freePort()
        let d = TunnelDefinition(name: "webhook", hostID: spec.hostID, kind: .remote, listenPort: remotePort, targetHost: "127.0.0.1", targetPort: local.port)
        m.start(d, spec: spec)
        #expect(await waitUntil(.seconds(10)) { m.state(d.id) == .active(connections: 0) })
        // O sshd de teste roda nesta máquina: conectar na porta dele é "estar no servidor".
        #expect(await TCPClient.roundTrip(port: remotePort, "POST /hook") == "pong:POST /hook")
        m.stop(d.id)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await TCPClient.roundTrip(port: remotePort, "x") == nil) // servidor parou de escutar
    }
}
