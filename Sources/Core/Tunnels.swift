import Foundation
import SSHKit
import Storage

public typealias ForwardKind = SSHKit.ForwardKind

/// Túnel pronto para abrir (cópia do TunnelRecord, sem SwiftData).
public struct TunnelDefinition: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var hostID: UUID
    public var kind: ForwardKind
    public var listenPort: Int
    public var targetHost: String
    public var targetPort: Int
    public var openWithSession: Bool
    public var keepInBackground: Bool
    public var localhostOnly: Bool

    public init(id: UUID = UUID(), name: String, hostID: UUID, kind: ForwardKind, listenPort: Int,
                targetHost: String = "", targetPort: Int = 0, openWithSession: Bool = true,
                keepInBackground: Bool = false, localhostOnly: Bool = true) {
        self.id = id; self.name = name; self.hostID = hostID; self.kind = kind; self.listenPort = listenPort
        self.targetHost = targetHost; self.targetPort = targetPort; self.openWithSession = openWithSession
        self.keepInBackground = keepInBackground; self.localhostOnly = localhostOnly
    }

    public init(_ r: TunnelRecord) {
        self.init(id: r.id, name: r.name, hostID: r.hostID, kind: ForwardKind(rawValue: r.kind) ?? .local,
                  listenPort: r.listenPort, targetHost: r.targetHost, targetPort: r.targetPort,
                  openWithSession: r.openWithSession, keepInBackground: r.keepInBackground, localhostOnly: r.localhostOnly)
    }

    /// Como o SSHKit escuta. Remoto "só localhost" pede ao servidor para escutar em localhost
    /// (aberto para todos depende do GatewayPorts no sshd).
    public var forwardSpec: ForwardSpec {
        switch kind {
        case .local, .dynamic:
            ForwardSpec(kind: kind, listenHost: localhostOnly ? "127.0.0.1" : "0.0.0.0", listenPort: listenPort,
                        targetHost: targetHost, targetPort: targetPort)
        case .remote:
            ForwardSpec(kind: kind, listenHost: localhostOnly ? "localhost" : "", listenPort: listenPort,
                        targetHost: targetHost, targetPort: targetPort)
        }
    }

    /// Resumo da linha (Figma 15): "localhost:5433 → 10.0.2.10:5432".
    public func summary(hostAlias: String) -> String {
        switch kind {
        case .local: "localhost:\(listenPort) → \(targetHost):\(targetPort)"
        case .remote: "\(hostAlias):\(listenPort) → \(targetHost):\(targetPort)"
        case .dynamic: "SOCKS5 em localhost:\(listenPort)"
        }
    }

    /// Problemas que impedem salvar (vazio = ok).
    public var problems: [String] {
        var out: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Dê um nome ao túnel.") }
        if !(1...65535).contains(listenPort) { out.append("Porta \(kind == .remote ? "no servidor" : "local") entre 1 e 65535.") }
        if kind != .dynamic {
            if targetHost.trimmingCharacters(in: .whitespaces).isEmpty || targetHost.contains(" ") { out.append("Informe o destino (host:porta).") }
            if !(1...65535).contains(targetPort) { out.append("Porta de destino entre 1 e 65535.") }
        }
        return out
    }

    /// "10.0.2.10:5432" ou "[::1]:5432" → (host, porta).
    public static func parseDestination(_ s: String) -> (host: String, port: Int)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("["), let close = t.firstIndex(of: "]") {
            let host = String(t[t.index(after: t.startIndex)..<close])
            let rest = t[t.index(after: close)...]
            guard rest.hasPrefix(":"), let p = Int(rest.dropFirst()), !host.isEmpty else { return nil }
            return (host, p)
        }
        guard let i = t.lastIndex(of: ":"), let p = Int(t[t.index(after: i)...]) else { return nil }
        let host = String(t[..<i])
        return host.isEmpty || host.contains(":") ? nil : (host, p)
    }
}

/// Liga e desliga túneis. Cada túnel tem a própria conexão SSH: fechar a janela da sessão
/// não derruba um túnel marcado para ficar em segundo plano.
@MainActor
@Observable
public final class TunnelManager {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case active(connections: Int)
        case failed(String)

        public var isOn: Bool {
            switch self { case .starting, .active: true; default: false }
        }
    }

    public private(set) var states: [UUID: State] = [:]
    /// Último problema numa conexão de um túnel ativo (ex.: destino recusou).
    public private(set) var lastIssue: [UUID: String] = [:]

    @ObservationIgnored private let manager: SessionManager
    @ObservationIgnored private var running: [UUID: Running] = [:]
    /// Conexões abertas por túnel (contadas desde o início, mesmo antes de ficar "ativo").
    @ObservationIgnored private var connections: [UUID: Int] = [:]

    private struct Running {
        var forward: (any ActiveForward)?
        var transport: (any SSHTransport)?
        var task: Task<Void, Never>?
        let startedBySession: Bool
        let definition: TunnelDefinition
    }

    public init(manager: SessionManager) { self.manager = manager }

    public func state(_ id: UUID) -> State { states[id] ?? .stopped }
    public var activeCount: Int { states.values.filter(\.isOn).count }

    public func start(_ def: TunnelDefinition, spec: HostSpec, bySession: Bool = false) {
        guard !state(def.id).isOn else { return }
        states[def.id] = .starting
        lastIssue[def.id] = nil
        connections[def.id] = 0
        let manager = manager
        let id = def.id
        let task = Task { [weak self] in
            let (options, known) = await SessionManager.prepare(spec: spec, typedPassword: nil, vault: manager.vault, prompter: manager.prompter,
                                                                knownHostsURL: manager.knownHostsURL, extraTrust: manager.trustedThisRun)
            do {
                let (transport, _) = try await manager.connector.connect(chain: spec.chain, knownHosts: known, options: options)
                guard !Task.isCancelled, let self else { await transport.close(); return }
                self.running[id]?.transport = transport
                let fwd = try await transport.forward(def.forwardSpec) { event in
                    Task { @MainActor [weak self] in self?.handle(event, id) }
                }
                guard !Task.isCancelled else { await fwd.stop(); await transport.close(); return }
                self.running[id]?.forward = fwd
                if case .starting = self.state(id) { self.states[id] = .active(connections: self.connections[id] ?? 0) }
                transport.onDisconnect { [weak self] in Task { @MainActor [weak self] in self?.dropped(id) } }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                let t = self.running.removeValue(forKey: id)?.transport
                await t?.close()
                self.states[id] = .failed(SessionManager.describe(error))
            }
        }
        running[id] = Running(task: task, startedBySession: bySession, definition: def)
    }

    public func stop(_ id: UUID) {
        guard let r = running.removeValue(forKey: id) else {
            if case .failed = state(id) { states[id] = .stopped }
            return
        }
        states[id] = .stopped
        r.task?.cancel()
        Task {
            await r.forward?.stop()
            await r.transport?.close()
        }
    }

    public func stopAll() { for id in Array(running.keys) { stop(id) } }

    /// A interface avisa quando o número de sessões abertas num host muda.
    /// Primeira sessão: liga os túneis "abrir ao conectar". Última fechou: desliga os que ela ligou,
    /// menos os marcados para ficar em segundo plano.
    public func sessionsChanged(hostID: UUID, openCount: Int, definitions: [TunnelDefinition], spec: () -> HostSpec?) {
        if openCount > 0 {
            let toStart = definitions.filter { $0.hostID == hostID && $0.openWithSession && !state($0.id).isOn }
            guard !toStart.isEmpty, let s = spec() else { return }
            for d in toStart { start(d, spec: s, bySession: true) }
        } else {
            for (id, r) in running where r.definition.hostID == hostID && r.startedBySession && !r.definition.keepInBackground {
                stop(id)
            }
        }
    }

    private func handle(_ event: ForwardEvent, _ id: UUID) {
        guard running[id] != nil else { return }
        let n = connections[id] ?? 0
        switch event {
        case .opened: connections[id] = n + 1
        case .closed: connections[id] = max(0, n - 1)
        case .failed(let m): lastIssue[id] = m
        }
        if case .active = state(id) { states[id] = .active(connections: connections[id] ?? 0) }
    }

    private func dropped(_ id: UUID) {
        guard let r = running.removeValue(forKey: id) else { return }
        states[id] = .failed("a conexão com o servidor caiu")
        Task { await r.forward?.stop() }
    }
}

extension SessionManager {
    /// Mensagem curta para erros de conexão fora do terminal (lote de snippets, túneis).
    nonisolated static func describe(_ error: Error) -> String {
        if let e = error as? ForwardError { return e.description }
        if let e = error as? SSHConnectError {
            if let rej = e.hostKeyRejection {
                return rej.observation.status == .unknown
                    ? "host ainda não confiado: conecte uma vez pelo terminal para conferir o fingerprint"
                    : "a chave do servidor mudou: conexão bloqueada"
            }
            if e.isAuthenticationFailure { return "o servidor recusou as credenciais (salve a senha ou a chave no editor do host)" }
            return e.description
        }
        return "\(error)"
    }
}
