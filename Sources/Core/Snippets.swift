import Foundation
import Observation
import SSHKit
import Storage

/// Variáveis `{{nome}}` de um snippet (tela 12).
public enum SnippetTemplate {
    /// Nomes na ordem em que aparecem, sem repetir. Aceita letras, números, _ e - (inclusive acentos).
    public static func variables(in command: String) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for name in matches(command).map(\.name) where seen.insert(name).inserted { out.append(name) }
        return out
    }

    /// Troca cada `{{nome}}` pelo valor. Variável sem valor fica como está (e é listada em `missing`).
    public static func render(_ command: String, values: [String: String]) -> (text: String, missing: [String]) {
        var text = command, missing: [String] = []
        for m in matches(command).reversed() {
            if let v = values[m.name], !v.isEmpty {
                text.replaceSubrange(m.range, with: v)
            } else if !missing.contains(m.name) {
                missing.insert(m.name, at: 0)
            }
        }
        return (text, missing)
    }

    struct Match { let name: String; let range: Range<String.Index> }

    static func matches(_ s: String) -> [Match] {
        var out: [Match] = []
        var i = s.startIndex
        while let open = s.range(of: "{{", range: i..<s.endIndex) {
            guard let close = s.range(of: "}}", range: open.upperBound..<s.endIndex) else { break }
            let name = s[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                out.append(Match(name: name, range: open.lowerBound..<close.upperBound))
            }
            i = close.upperBound
        }
        return out
    }
}

/// Hosts de produção pedem confirmação antes de rodar um snippet (pode desligar por snippet).
public enum ProductionCheck {
    static let markers = ["prod", "produção", "producao", "production"]

    @MainActor
    public static func isProduction(_ host: HostRecord) -> Bool {
        let names = [host.group?.name ?? ""] + (host.tags ?? []).map(\.name)
        return names.contains { n in markers.contains { n.lowercased().contains($0) } }
    }
}

/// Execução de um comando em vários hosts (tela 13): resultado e saída de cada um.
@MainActor
@Observable
public final class BatchRun: Identifiable {
    public enum Mode: String, CaseIterable, Sendable { case parallel, sequential }

    @MainActor
    @Observable
    public final class HostResult: Identifiable {
        public enum State: Equatable { case waiting, running, success, failed(exitCode: Int?), error(String), cancelled }
        public let id: UUID
        public let alias: String
        public internal(set) var state: State = .waiting
        public internal(set) var output = ""
        public internal(set) var duration: Duration?
        public internal(set) var truncated = false
        init(id: UUID, alias: String) { self.id = id; self.alias = alias }
        public var isFailure: Bool {
            switch state { case .failed, .error: true; default: false }
        }
    }

    public let id = UUID()
    public let title: String
    public let command: String
    public let mode: Mode
    public private(set) var results: [HostResult]
    public private(set) var isRunning = false

    @ObservationIgnored private let specs: [HostSpec]
    @ObservationIgnored private let manager: SessionManager? // forte: o gerenciador não guarda as execuções, não há ciclo
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Tempo máximo por host (conectar + executar).
    @ObservationIgnored public var timeout: Duration = .seconds(120)

    public init(title: String, command: String, specs: [HostSpec], mode: Mode, manager: SessionManager) {
        self.title = title
        self.command = command
        self.specs = specs
        self.mode = mode
        self.manager = manager
        self.results = specs.map { HostResult(id: $0.hostID, alias: $0.alias) }
    }

    public var successCount: Int { results.filter { $0.state == .success }.count }
    public var failureCount: Int { results.filter(\.isFailure).count }

    public func start() { run(only: nil) }

    /// "Repetir nos com erro".
    public func retryFailures() {
        let ids = Set(results.filter(\.isFailure).map(\.id))
        guard !ids.isEmpty else { return }
        run(only: ids)
    }

    public func cancel() {
        task?.cancel()
        for r in results where r.state == .running || r.state == .waiting { r.state = .cancelled }
        isRunning = false
    }

    private func run(only ids: Set<UUID>?) {
        guard let manager, !isRunning else { return }
        isRunning = true
        let targets = specs.filter { ids?.contains($0.hostID) ?? true }
        for t in targets { result(t.hostID)?.state = .waiting; result(t.hostID)?.output = "" }
        let command = command, mode = mode, timeout = timeout
        task = Task { [weak self] in
            if mode == .parallel {
                await withTaskGroup(of: Void.self) { group in
                    for spec in targets { group.addTask { await self?.runOne(spec, command: command, manager: manager, timeout: timeout) } }
                }
            } else {
                for spec in targets where !Task.isCancelled { await self?.runOne(spec, command: command, manager: manager, timeout: timeout) }
            }
            self?.isRunning = false
        }
    }

    private func result(_ id: UUID) -> HostResult? { results.first { $0.id == id } }

    private func runOne(_ spec: HostSpec, command: String, manager: SessionManager, timeout: Duration) async {
        guard let r = result(spec.hostID), !Task.isCancelled else { return }
        r.state = .running
        let start = ContinuousClock.now
        let (options, known) = await SessionManager.prepare(spec: spec, typedPassword: nil, vault: manager.vault, prompter: manager.prompter,
                                                            knownHostsURL: manager.knownHostsURL, extraTrust: manager.trustedThisRun)
        let connector = manager.connector
        do {
            let outcome = try await withThrowingTaskGroup(of: CommandResult.self) { group in
                group.addTask {
                    let (transport, _) = try await connector.connect(chain: spec.chain, knownHosts: known, options: options)
                    defer { Task { await transport.close() } }
                    return try await transport.run(command, limit: 256 * 1024)
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw BatchTimeout()
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            r.output = String(decoding: outcome.output, as: UTF8.self)
            r.truncated = outcome.truncated
            r.state = outcome.exitCode == 0 ? .success : .failed(exitCode: outcome.exitCode)
        } catch is CancellationError {
            r.state = .cancelled
        } catch is BatchTimeout {
            r.state = .error("sem resposta em \(Int(timeout.components.seconds)) s")
        } catch {
            r.state = .error(SessionManager.describe(error))
        }
        r.duration = ContinuousClock.now - start
    }

    struct BatchTimeout: Error {}
}
