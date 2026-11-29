import Foundation
import Observation
import SSHKit
import Storage

public typealias ProbeResult = SSHKit.ProbeResult

/// Status online/offline e latência dos hosts (v1, onda 6).
@MainActor
@Observable
public final class HostMonitor {
    public struct Status: Equatable, Sendable {
        public let result: ProbeResult
        public let checkedAt: Date
        /// Sondado pelo jump host (o destino costuma ter IP privado).
        public let via: String?
    }

    /// O que sondar para um host: o próprio endereço, ou o do primeiro salto.
    public struct Target: Sendable, Equatable {
        public let hostID: UUID
        public let hostname: String
        public let port: Int
        public let via: String?
    }

    public private(set) var statuses: [UUID: Status] = [:]
    public private(set) var isChecking = false
    /// Intervalo entre rodadas; nil = desligado.
    public var interval: Duration? = .seconds(300)

    @ObservationIgnored private let probe: @Sendable (String, Int) async -> ProbeResult
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let maxConcurrent: Int

    public init(maxConcurrent: Int = 8, probe: @escaping @Sendable (String, Int) async -> ProbeResult = { await HostProbe.probe(host: $0, port: $1) }) {
        self.probe = probe
        self.maxConcurrent = maxConcurrent
    }

    /// Alvos dos hosts com o monitor ligado. Saltos vêm da biblioteca ou do ~/.ssh/config.
    public static func targets(for hosts: [HostRecord], config: SSHConfig?) -> [Target] {
        hosts.filter(\.monitorStatus).compactMap { h in
            guard let jump = h.proxyJump.first else {
                return h.hostname.isEmpty ? nil : Target(hostID: h.id, hostname: h.hostname, port: h.port, via: nil)
            }
            if let j = hosts.first(where: { $0.alias == jump }) {
                return Target(hostID: h.id, hostname: j.hostname, port: j.port, via: jump)
            }
            guard let r = config?.resolve(jump) else { return nil }
            return Target(hostID: h.id, hostname: r.hostname, port: r.port, via: jump)
        }
    }

    /// Uma rodada: sonda cada endereço uma vez só (vários hosts atrás do mesmo salto dividem o resultado).
    public func refresh(_ targets: [Target], now: @escaping @Sendable () -> Date = Date.init) async {
        guard !targets.isEmpty else { return }
        isChecking = true
        defer { isChecking = false }
        let unique = Array(Set(targets.map { Endpoint(host: $0.hostname, port: $0.port) }))
        let probe = probe
        var results: [Endpoint: ProbeResult] = [:]
        await withTaskGroup(of: (Endpoint, ProbeResult).self) { group in
            var it = unique.makeIterator()
            for _ in 0..<maxConcurrent {
                guard let e = it.next() else { break }
                group.addTask { (e, await probe(e.host, e.port)) }
            }
            while let (e, r) = await group.next() {
                results[e] = r
                if let next = it.next() { group.addTask { (next, await probe(next.host, next.port)) } }
            }
        }
        let date = now()
        for t in targets {
            if let r = results[Endpoint(host: t.hostname, port: t.port)] {
                statuses[t.hostID] = Status(result: r, checkedAt: date, via: t.via)
            }
        }
        // Hosts que saíram do monitor (desligados ou apagados) perdem o status antigo.
        let ids = Set(targets.map(\.hostID))
        statuses = statuses.filter { ids.contains($0.key) }
    }

    /// Roda em loop enquanto `isActive()` for verdadeiro (app ativo e desbloqueado).
    public func start(targets: @escaping @MainActor () -> [Target], isActive: @escaping @MainActor () -> Bool) {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let _ = self.interval, isActive() { await self.refresh(targets()) }
                try? await Task.sleep(for: self.interval ?? .seconds(30))
            }
        }
    }

    public func stop() { loop?.cancel(); loop = nil }

    struct Endpoint: Hashable, Sendable { let host: String; let port: Int }
}
