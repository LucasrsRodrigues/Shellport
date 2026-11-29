import Foundation
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

@Suite("Snippets: variáveis")
struct SnippetTemplateTests {
    @Test func achaVariaveisNaOrdemSemRepetir() {
        #expect(SnippetTemplate.variables(in: "sudo systemctl restart {{serviço}} && journalctl -u {{serviço}} -n {{linhas}}") == ["serviço", "linhas"])
        #expect(SnippetTemplate.variables(in: "echo {{ }} {{a b}} {{ok_1}}") == ["ok_1"]) // nomes inválidos são ignorados
        #expect(SnippetTemplate.variables(in: "awk '{print $1}' {{arq}}") == ["arq"]) // chaves simples do awk não contam
    }

    @Test func substituiEListaOQueFalta() {
        let r = SnippetTemplate.render("restart {{s}} && tail -n {{n}} {{s}}.log", values: ["s": "api"])
        #expect(r.text == "restart api && tail -n {{n}} api.log")
        #expect(r.missing == ["n"])
        #expect(SnippetTemplate.render("ls", values: [:]).missing.isEmpty)
    }

    @Test func padroesSobrevivemAoBanco() {
        let s = SnippetRecord(name: "x", command: "{{a}} {{b}}")
        s.defaults = ["b": "2", "a": "x=y"]
        #expect(s.variableDefaults == ["a=x=y", "b=2"])
        #expect(s.defaults == ["a": "x=y", "b": "2"])
    }

    @Test @MainActor func detectaProducaoPorGrupoOuTag() {
        let g = GroupRecord(name: "Produção")
        let a = HostRecord(alias: "a", hostname: "h", user: "u"); a.group = g
        let b = HostRecord(alias: "b", hostname: "h", user: "u"); b.tags = [TagRecord(name: "prod-eu")]
        let c = HostRecord(alias: "c", hostname: "h", user: "u"); c.group = GroupRecord(name: "Staging")
        #expect(ProductionCheck.isProduction(a))
        #expect(ProductionCheck.isProduction(b))
        #expect(!ProductionCheck.isProduction(c))
    }
}

/// Servidor falso para lote: resultado por hostname; "nao-confiado" falha na chave do host.
final class BatchFakeConnector: SSHConnector, @unchecked Sendable {
    let results: [String: CommandResult]
    let delay: Duration
    private let lock = NSLock()
    private var running = 0
    private(set) var maxParallel = 0

    init(results: [String: CommandResult], delay: Duration = .milliseconds(50)) {
        self.results = results; self.delay = delay
    }

    func connect(chain: [ResolvedHost], knownHosts: KnownHosts, options: ConnectOptions) async throws -> (any SSHTransport, ConnectReport) {
        let t = chain[chain.count - 1]
        if t.hostname == "nao-confiado" {
            let obs = HostKeyVerifier.Observation(host: t.hostname, port: 22, keyType: "ssh-ed25519", keyBlob: Data([1]), fingerprint: "SHA256:x", status: .unknown)
            throw SSHConnectError.failed(host: t.alias, underlying: HostKeyVerifier.Rejected(observation: obs), report: ConnectReport())
        }
        return (BatchFakeTransport(result: results[t.hostname] ?? CommandResult(output: Data(), exitCode: 0), delay: delay, owner: self), ConnectReport())
    }

    func enter() { lock.withLock { running += 1; maxParallel = max(maxParallel, running) } }
    func leave() { lock.withLock { running -= 1 } }
}

final class BatchFakeTransport: SSHTransport, @unchecked Sendable {
    let result: CommandResult, delay: Duration
    weak var owner: BatchFakeConnector?
    init(result: CommandResult, delay: Duration, owner: BatchFakeConnector) { self.result = result; self.delay = delay; self.owner = owner }
    func run(_ command: String, limit: Int) async throws -> CommandResult {
        owner?.enter(); defer { owner?.leave() }
        try await Task.sleep(for: delay)
        return result
    }
    func exec(_ command: String) async throws -> (output: Data, exitCode: Int) { (Data(), 0) }
    func execCountingBytes(_ command: String) async throws -> Int { 0 }
    func listDirectory(_ path: String) async throws -> [RemoteEntry] { [] }
    func upload(_ data: Data, to path: String) async throws {}
    func download(_ path: String) async throws -> Data { Data() }
    func remove(_ path: String) async throws {}
    func openFileSystem() async throws -> any RemoteFileSystem { MemoryFileSystem() }
    func openShell(cols: Int, rows: Int, term: String) -> ShellSession { ShellSession.demo(text: "") }
    func close() async {}
}

@Suite("Snippets: executar em vários hosts", .serialized)
@MainActor
struct BatchRunTests {
    func spec(_ alias: String, _ host: String) -> HostSpec {
        HostSpec(hostID: UUID(), alias: alias, chain: [ResolvedHost(alias: alias, hostname: host, user: "u")], secretRef: nil)
    }

    func manager(_ c: BatchFakeConnector) -> SessionManager {
        SessionManager(connector: c, vault: InMemoryVault(), knownHostsURL: URL(fileURLWithPath: "/dev/null"))
    }

    @Test func resultadoPorHostERepetirOsComErro() async {
        let c = BatchFakeConnector(results: [
            "a": CommandResult(output: Data("active (running)\n".utf8), exitCode: 0),
            "b": CommandResult(output: Data("Unit api.service not found.\n".utf8), exitCode: 5),
        ])
        let run = BatchRun(title: "Reiniciar", command: "systemctl restart api", specs: [spec("a", "a"), spec("b", "b"), spec("c", "nao-confiado")], mode: .parallel, manager: manager(c))
        run.start()
        #expect(await waitUntil { !run.isRunning && run.results.allSatisfy { $0.state != .waiting && $0.state != .running } })
        #expect(run.results[0].state == .success)
        #expect(run.results[0].output.contains("active"))
        #expect(run.results[1].state == .failed(exitCode: 5))
        #expect(run.results[1].output.contains("not found"))
        guard case .error(let msg) = run.results[2].state else { Issue.record("esperava erro"); return }
        #expect(msg.contains("ainda não confiado"))
        #expect(run.successCount == 1 && run.failureCount == 2)
        #expect(c.maxParallel == 2) // "a" e "b" rodaram juntos

        run.retryFailures()
        #expect(await waitUntil { !run.isRunning })
        #expect(run.results[0].state == .success) // o que deu certo não roda de novo
        #expect(run.results[1].state == .failed(exitCode: 5))
    }

    @Test func umPorVezNaoSobrepoe() async {
        let c = BatchFakeConnector(results: [:])
        let run = BatchRun(title: "x", command: "true", specs: [spec("a", "a"), spec("b", "b"), spec("c", "c")], mode: .sequential, manager: manager(c))
        run.start()
        #expect(await waitUntil { !run.isRunning && run.successCount == 3 })
        #expect(c.maxParallel == 1)
    }

    @Test func tempoEsgotadoViraErro() async {
        let c = BatchFakeConnector(results: [:], delay: .seconds(5))
        let run = BatchRun(title: "x", command: "sleep 5", specs: [spec("a", "a")], mode: .parallel, manager: manager(c))
        run.timeout = .milliseconds(200)
        run.start()
        #expect(await waitUntil { !run.isRunning })
        guard case .error(let m) = run.results[0].state else { Issue.record("esperava erro"); return }
        #expect(m.contains("sem resposta"))
    }
}
