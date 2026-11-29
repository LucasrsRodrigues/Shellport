import AppKit
import AppUI
import Core
import Foundation
import SSHKit
import Storage
import SwiftData

// swift run Snapshots <pasta>: gera PNGs das telas (claro/escuro) para comparar com o Figma
// sem abrir o app. Sessões usam um servidor falso com saída de exemplo.

/// Servidor falso: host desconhecido até confiar; depois manda um terminal de exemplo.
final class DemoConnector: SSHConnector, @unchecked Sendable {
    let blob = Data((0..<51).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    func connect(chain: [ResolvedHost], knownHosts: KnownHosts, options: ConnectOptions) async throws -> (any SSHTransport, ConnectReport) {
        let t = chain[chain.count - 1]
        let status = knownHosts.check(host: t.hostname, port: t.port, keyType: "ssh-ed25519", keyBlob: blob)
        guard status == .trusted else {
            let obs = HostKeyVerifier.Observation(host: t.hostname, port: t.port, keyType: "ssh-ed25519", keyBlob: blob, fingerprint: KnownHosts.fingerprint(blob), status: status)
            throw SSHConnectError.failed(host: t.alias, underlying: HostKeyVerifier.Rejected(observation: obs), report: ConnectReport())
        }
        var r = ConnectReport(); r.authAttempts = ["agent:ssh-ed25519:id_ed25519 ✓"]
        return (DemoTransport(), r)
    }
}

final class DemoForward: ActiveForward, @unchecked Sendable {
    let boundPort: Int
    init(boundPort: Int) { self.boundPort = boundPort }
    func stop() async {}
}

final class DemoTransport: SSHTransport, @unchecked Sendable {
    func exec(_ command: String) async throws -> (output: Data, exitCode: Int) { (Data(), 0) }
    func execCountingBytes(_ command: String) async throws -> Int { 0 }
    func run(_ command: String, limit: Int) async throws -> CommandResult {
        CommandResult(output: Data("● api.service - ACME API\n     Active: active (running) since Sat 2026-11-28 09:52:14\n".utf8), exitCode: 0)
    }
    func listDirectory(_ path: String) async throws -> [RemoteEntry] { [] }
    func upload(_ data: Data, to path: String) async throws {}
    func download(_ path: String) async throws -> Data { Data() }
    func remove(_ path: String) async throws {}
    func openFileSystem() async throws -> any RemoteFileSystem { MemoryFileSystem.demo() }
    func close() async {}
    /// Túnel de mentira: os de banco e SOCKS já chegam com 2 conexões.
    func forward(_ spec: ForwardSpec, onEvent: @escaping @Sendable (ForwardEvent) -> Void) async throws -> any ActiveForward {
        if [5433, 1080].contains(spec.listenPort) { onEvent(.opened); onEvent(.opened) }
        return DemoForward(boundPort: spec.listenPort)
    }
    func openShell(cols: Int, rows: Int, term: String) -> ShellSession {
        let s = ShellSession.demo(text: """
        \u{1b}[2mLast login: Sat Nov 28 21:14:03 2026 from 189.40.12.7\u{1b}[0m\r
        \u{1b}[1;32mdeploy@prod-api-01\u{1b}[0m:\u{1b}[1;34m~\u{1b}[0m$ cd /srv/api && git status -sb\r
        ## \u{1b}[32mmain\u{1b}[0m...\u{1b}[31morigin/main\u{1b}[0m\r
        \u{1b}[31m M\u{1b}[0m config/production.yml\r
        \u{1b}[1;32mdeploy@prod-api-01\u{1b}[0m:\u{1b}[1;34m/srv/api\u{1b}[0m$ docker compose ps\r
        \u{1b}[1mNAME           IMAGE             STATUS       PORTS\u{1b}[0m\r
        api-web-1      acme/api:2.14.0   \u{1b}[32mUp 3 days\u{1b}[0m    0.0.0.0:8080->8080/tcp\r
        api-worker-1   acme/api:2.14.0   \u{1b}[32mUp 3 days\u{1b}[0m\r
        api-redis-1    redis:7-alpine    \u{1b}[32mUp 3 days\u{1b}[0m    6379/tcp\r
        \u{1b}[1;32mdeploy@prod-api-01\u{1b}[0m:\u{1b}[1;34m/srv/api\u{1b}[0m$ 
        """)
        return s
    }
}

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func save(_ data: Data?, _ name: String) {
    guard let data else { print("✗ \(name)"); return }
    let url = out.appendingPathComponent("\(name).png")
    do { try data.write(to: url); print("✓ \(url.path)") } catch { print("✗ \(name): \(error)") }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApplication.shared.setActivationPolicy(.prohibited)
    do {
        let filled = try LibraryStore.makeContainer(inMemory: true)
        SampleLibrary.seed(filled.mainContext)
        let empty = try LibraryStore.makeContainer(inMemory: true)
        let kh = FileManager.default.temporaryDirectory.appendingPathComponent("snap-kh-\(UUID().uuidString)")
        try Data().write(to: kh)
        // Sonda falsa: latências da tela 01 do Figma, um host fora do ar.
        let demoLatency: [String: Int] = ["10.0.1.21": 24, "10.0.1.22": 31, "10.0.2.10": 28, "stg.acme.dev": 45, "203.0.113.42": 112, "198.51.100.7": 88]
        let monitor = HostMonitor { host, _ in
            if let ms = demoLatency[host] { return .online(latency: .milliseconds(ms), banner: "SSH-2.0-OpenSSH_9.6") }
            return host == "10.1.2.10" ? .notSSH(latency: .milliseconds(9)) : .offline(reason: "conexão recusada")
        }
        let services = AppServices(container: filled, sessions: SessionManager(connector: DemoConnector(), vault: InMemoryVault(), knownHostsURL: kh), monitor: monitor)
        monitor.stop()
        let statusTask = Task { await monitor.refresh(services.statusTargetsForSnapshots()) }
        while monitor.statuses.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        _ = statusTask
        services.terminalUsesMetal = false
        let size = CGSize(width: 1280, height: 760)

        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, selecting: "prod-api-01"), "01-hosts-light")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: true, selecting: "prod-api-01"), "01-hosts-dark")
        save(ScreenRenderer.renderRoot(container: empty, services: services, size: size, dark: false), "10a-empty-light")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, selecting: "prod-api-01", inspector: true), "03-inspector-light")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: true, selecting: "prod-api-01", inspector: true), "03-inspector-dark")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, quickSearch: true), "02-quicksearch-light")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, selecting: "prod-api-01", list: true), "09-list-light")

        // Sessão: primeiro o diálogo de host novo (06a), depois conectado (04).
        let host = try filled.mainContext.fetch(FetchDescriptor<HostRecord>()).first { $0.alias == "prod-api-01" }!
        let spec = HostSpec.make(for: host, library: [host], config: nil)
        let session = services.sessions.open(spec)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        save(ScreenRenderer.renderDialog(session.id, services: services, dark: false), "06a-trust-light")
        session.trust(save: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        _ = ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1100, height: 520), dark: false) // aquece: o parser é assíncrono
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        save(ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1100, height: 520), dark: false), "04-session-light")
        save(ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1100, height: 520), dark: true), "04-session-dark")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, selecting: "prod-api-01"), "01-hosts-with-session-light")
        _ = ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1280, height: 640), dark: false, showFiles: true) // abre o SFTP
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        save(ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1280, height: 640), dark: false, showFiles: true), "05-sftp-light")
        save(ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1280, height: 640), dark: true, showFiles: true), "05-sftp-dark")
        _ = ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1280, height: 560), dark: false, split: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        save(ScreenRenderer.renderSession(session.id, services: services, size: CGSize(width: 1280, height: 560), dark: false, split: true), "04-split-light")
        ScreenRenderer.seedKeys(filled.mainContext)
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, keys: true), "07-keys-light")
        save(ScreenRenderer.renderSettings(services: services, container: filled, tab: 1, dark: false), "08a-terminal-light")
        save(ScreenRenderer.renderSettings(services: services, container: filled, tab: 2, dark: false), "08b-security-light")
        save(ScreenRenderer.renderSettings(services: services, container: filled, tab: 0, dark: false), "08c-general-light")
        save(ScreenRenderer.renderSettings(services: services, container: filled, tab: 3, dark: true), "08d-shortcuts-dark")
        ScreenRenderer.seedSnippets(filled.mainContext)
        save(ScreenRenderer.renderSnippets(container: filled, services: services, selecting: "Reiniciar serviço", size: size, dark: false), "12-snippets-light")
        save(ScreenRenderer.renderSnippets(container: filled, services: services, selecting: "Reiniciar serviço", size: size, dark: true), "12-snippets-dark")
        save(ScreenRenderer.renderBatch(container: filled, services: services, snippet: "Reiniciar serviço", dark: false), "13-batch-light")
        save(ScreenRenderer.renderSessionWithSnippets(session.id, services: services, container: filled, dark: false), "14-session-snippets-light")
        // Túneis: confia nos hosts dos túneis ligados (o servidor de mentira só aceita hosts conhecidos).
        let blob = DemoConnector().blob
        let trusted = ["10.0.2.10", "ci.acme.dev", "10.1.2.10"].map { "\($0) ssh-ed25519 \(blob.base64EncodedString())\n" }.joined()
        if let h = try? FileHandle(forWritingTo: kh) { h.seekToEndOfFile(); h.write(Data(trusted.utf8)); try? h.close() }
        let tunnels = ScreenRenderer.seedTunnels(filled.mainContext)
        save(ScreenRenderer.renderTunnels(container: filled, services: services, start: Array(tunnels.prefix(3)), editing: tunnels[0].id, size: size, dark: false), "15-tunnels-light")
        save(ScreenRenderer.renderTunnels(container: filled, services: services, start: Array(tunnels.prefix(3)), editing: tunnels[0].id, size: size, dark: true), "15-tunnels-dark")
        if let h = (try? filled.mainContext.fetch(FetchDescriptor<HostRecord>()))?.first(where: { $0.alias == "prod-db-primary" }) { h.isFavorite = true }
        save(ScreenRenderer.renderMenuBar(container: filled, services: services, dark: false), "19a-menubar-light")
        save(ScreenRenderer.renderMenuBar(container: filled, services: services, dark: true), "19a-menubar-dark")
        save(ScreenRenderer.renderLauncher(container: filled, services: services, query: "db", dark: false), "19b-launcher-light")
        save(ScreenRenderer.renderLauncher(container: filled, services: services, query: "db", dark: true), "19b-launcher-dark")
        ScreenRenderer.seedSecureEnclaveKey(filled.mainContext)
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false, keys: true), "17-keys-se-light")
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: true, keys: true), "17-keys-se-dark")
        save(ScreenRenderer.renderNewKey(container: filled, services: services, dark: false), "16a-new-key-light")
        save(ScreenRenderer.renderNewKey(container: filled, services: services, dark: true), "16a-new-key-dark")
        save(ScreenRenderer.renderInstallKey(container: filled, services: services, dark: false), "16b-install-key-light")
        services.lock.promptsAutomatically = false
        services.lock.lock()
        save(ScreenRenderer.renderRoot(container: filled, services: services, size: size, dark: false), "11-locked-light")
        try? FileManager.default.removeItem(at: kh)
    } catch {
        print("erro: \(error)")
    }
}
