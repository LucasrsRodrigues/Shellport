import Foundation
import Network

/// Resultado da sonda de status (cards e lista).
public enum ProbeResult: Sendable, Equatable {
    /// Servidor SSH respondeu. `latency` = tempo até a conexão TCP abrir.
    case online(latency: Duration, banner: String)
    /// Porta aberta, mas quem respondeu não é SSH (ou não respondeu a identificação a tempo).
    case notSSH(latency: Duration)
    /// Não conectou (recusado, sem rota, DNS, tempo esgotado).
    case offline(reason: String)

    public var latencyMilliseconds: Int? {
        switch self {
        case .online(let l, _), .notSSH(let l):
            let c = l.components
            return Int(Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15)
        case .offline: return nil
        }
    }
}

/// Sonda leve: conecta via TCP, lê a identificação "SSH-2.0-…" e fecha, sem autenticar.
/// Cada sonda aparece no log do sshd como conexão encerrada antes do login (ver V1.md sobre fail2ban).
public enum HostProbe {
    public static func probe(host: String, port: Int, timeout: Duration = .seconds(4)) async -> ProbeResult {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return .offline(reason: "porta inválida") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let state = ProbeState()
        let queue = DispatchQueue(label: "app.sshclient.probe")
        let start = ContinuousClock.now

        let result: ProbeResult = await withCheckedContinuation { cont in
            state.setContinuation(cont)
            connection.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    let latency = ContinuousClock.now - start
                    // Manda a nossa identificação (servidor educado registra menos ruído) e lê a dele.
                    connection.send(content: Data("SSH-2.0-SSHClient_status\r\n".utf8), completion: .idempotent)
                    connection.receive(minimumIncompleteLength: 4, maximumLength: 255) { data, _, _, _ in
                        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        if let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("SSH-") }) {
                            state.finish(.online(latency: latency, banner: String(line).trimmingCharacters(in: .whitespacesAndNewlines)))
                        } else {
                            state.finish(.notSSH(latency: latency))
                        }
                    }
                case .waiting(let error):
                    // Recusado/sem rota: o Network fica tentando; para nós já é offline.
                    state.finish(.offline(reason: Self.describe(error)))
                case .failed(let error):
                    state.finish(.offline(reason: Self.describe(error)))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout.timeInterval) {
                state.finish(.offline(reason: "sem resposta em \(Int(timeout.timeInterval)) s"))
            }
        }
        connection.cancel()
        return result
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code) where code == .ECONNREFUSED: return "conexão recusada"
        case .posix(let code) where code == .EHOSTUNREACH || code == .ENETUNREACH: return "sem rota até o host"
        case .posix(let code) where code == .ETIMEDOUT: return "tempo esgotado"
        case .dns: return "nome não encontrado (DNS)"
        default: return error.localizedDescription
        }
    }

    /// Garante que a continuação é chamada uma única vez (vários eventos podem chegar).
    final class ProbeState: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<ProbeResult, Never>?
        func setContinuation(_ c: CheckedContinuation<ProbeResult, Never>) { lock.withLock { cont = c } }
        func finish(_ r: ProbeResult) {
            let c: CheckedContinuation<ProbeResult, Never>? = lock.withLock { defer { cont = nil }; return cont }
            c?.resume(returning: r)
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
