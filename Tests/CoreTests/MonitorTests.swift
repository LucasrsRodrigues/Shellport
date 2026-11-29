import Foundation
import Network
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

@Suite("Status dos hosts")
@MainActor
struct HostMonitorTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ s: String) { lock.withLock { list.append(s) } }
        var all: [String] { lock.withLock { list } }
    }

    @Test func sondaCadaEnderecoUmaVezESaltoDaOStatusAoDestino() async {
        let bastion = HostRecord(alias: "bastion", hostname: "b.acme.io", port: 2222, user: "u")
        let a = HostRecord(alias: "prod-a", hostname: "10.0.0.1", user: "u", proxyJump: ["bastion"])
        let b = HostRecord(alias: "prod-b", hostname: "10.0.0.2", user: "u", proxyJump: ["bastion"])
        let off = HostRecord(alias: "quieto", hostname: "q.acme.io", user: "u"); off.monitorStatus = false
        let down = HostRecord(alias: "fora", hostname: "f.acme.io", user: "u")
        let calls = Calls()
        let monitor = HostMonitor { host, port in
            calls.add("\(host):\(port)")
            return host == "f.acme.io" ? .offline(reason: "conexão recusada") : .online(latency: .milliseconds(24), banner: "SSH-2.0-OpenSSH_9.6")
        }
        let targets = HostMonitor.targets(for: [bastion, a, b, off, down], config: nil)
        #expect(targets.count == 4) // "quieto" fica de fora
        await monitor.refresh(targets)

        #expect(Set(calls.all) == ["b.acme.io:2222", "f.acme.io:22"]) // bastion sondado uma vez só
        #expect(calls.all.count == 2)
        #expect(monitor.statuses[a.id]?.via == "bastion")
        #expect(monitor.statuses[a.id]?.result.latencyMilliseconds == 24)
        #expect(monitor.statuses[down.id]?.result == .offline(reason: "conexão recusada"))
        #expect(monitor.statuses[off.id] == nil)

        // Desligar o monitor de um host apaga o status antigo na próxima rodada.
        a.monitorStatus = false
        await monitor.refresh(HostMonitor.targets(for: [bastion, a, b, off, down], config: nil))
        #expect(monitor.statuses[a.id] == nil)
    }

    @Test func saltoDoSshConfigQuandoNaoEstaNaBiblioteca() {
        let h = HostRecord(alias: "interno", hostname: "10.9.9.9", user: "u", proxyJump: ["gw"])
        let cfg = SSHConfig(contents: "Host gw\n  HostName gw.acme.io\n  Port 2200")
        let t = HostMonitor.targets(for: [h], config: cfg)
        #expect(t == [.init(hostID: h.id, hostname: "gw.acme.io", port: 2200, via: "gw")])
    }
}

@Suite("Sonda de rede", .serialized)
struct HostProbeTests {
    @Test func portaFechadaEhOffline() async {
        let r = await HostProbe.probe(host: "127.0.0.1", port: 1, timeout: .seconds(2))
        guard case .offline = r else { Issue.record("esperava offline, veio \(r)"); return }
    }

    @Test func servidorQueNaoEhSSH() async throws {
        // Servidor TCP local que responde como HTTP.
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            c.send(content: Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
        }
        let ready = AsyncStream<UInt16> { cont in
            listener.stateUpdateHandler = { if case .ready = $0 { cont.yield(listener.port!.rawValue); cont.finish() } }
            listener.start(queue: .global())
        }
        var it = ready.makeAsyncIterator()
        let port = try #require(await it.next())
        defer { listener.cancel() }
        let r = await HostProbe.probe(host: "127.0.0.1", port: Int(port), timeout: .seconds(2))
        guard case .notSSH = r else { Issue.record("esperava notSSH, veio \(r)"); return }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["E2E_SSH"] != nil))
    func sshdDeVerdadeEhOnlineComBanner() async throws {
        let target = try #require(ProcessInfo.processInfo.environment["E2E_SSH"])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        let r = await HostProbe.probe(host: String(parts[0]), port: parts.count > 1 ? Int(parts[1])! : 22)
        guard case .online(_, let banner) = r else { Issue.record("esperava online, veio \(r)"); return }
        #expect(banner.hasPrefix("SSH-2.0-OpenSSH"))
        #expect((r.latencyMilliseconds ?? 999) < 200)
    }
}
