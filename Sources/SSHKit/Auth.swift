import Foundation
import NIOCore
import NIOSSH

/// Uma credencial na fila de autenticação.
enum Credential: @unchecked Sendable {
    /// Chave do ssh-agent (quem assina é o agent).
    case agent(label: String, key: NIOSSHPrivateKey)
    /// Chave em arquivo, carregada só quando chega a vez dela (a passphrase só é pedida se precisar).
    case file(path: String)
    /// Chave já carregada (ex.: reserva "ssh-rsa" SHA-1 de uma chave RSA).
    case loaded(label: String, key: NIOSSHPrivateKey)
    case password(String)
}

/// Oferece as credenciais em ordem no mesmo handshake, como o OpenSSH: agent, IdentityFile, senha.
/// O NIOSSH chama de novo a cada recusa do servidor (o fork do Citadel mantém o delegate na fila).
final class SequentialAuth: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private var queue: [Credential]
    private let passphrase: @Sendable (String) -> String?
    private let lock = NSLock()
    private var attempted: [String] = []
    private var warnings: [String] = []

    init(username: String, credentials: [Credential], passphrase: @escaping @Sendable (String) -> String?) {
        self.username = username
        self.queue = credentials
        self.passphrase = passphrase
    }

    var attemptedSnapshot: [String] { lock.withLock { attempted } }
    var warningsSnapshot: [String] { lock.withLock { warnings } }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        lock.lock()
        defer { lock.unlock() }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            switch next {
            case .agent(let label, let key), .loaded(let label, let key):
                guard availableMethods.contains(.publicKey) else { continue }
                attempted.append(label)
                nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key))))
                return
            case .file(let path):
                guard availableMethods.contains(.publicKey) else { continue }
                do {
                    let key = try KeyLoader.load(path: path, passphrase: passphrase)
                    if let legacy = key.legacyFallback {
                        // Reserva SHA-1 logo depois, para servidores que não conhecem rsa-sha2.
                        queue.insert(.loaded(label: "publickey:ssh-rsa(sha1):\((path as NSString).lastPathComponent)", key: legacy), at: 0)
                    }
                    attempted.append("publickey:\(key.kind):\((path as NSString).lastPathComponent)")
                    nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key.privateKey))))
                    return
                } catch {
                    warnings.append("\(error)")
                    continue
                }
            case .password(let pw):
                guard availableMethods.contains(.password) else { continue }
                attempted.append("password")
                nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .password(.init(password: pw))))
                return
            }
        }
        nextChallengePromise.succeed(nil) // acabaram as opções: autenticação falha
    }
}

/// Política de confiança na chave do servidor.
public enum TrustPolicy: Sendable {
    /// Só aceita chaves que já estão no known_hosts (padrão seguro).
    case strict
    /// Aceita chave nova (desconhecida), mas nunca uma chave que mudou.
    case acceptNew
}

/// Valida a chave do servidor contra o known_hosts e guarda o que foi visto, para o relatório.
public final class HostKeyVerifier: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    public struct Observation: Sendable, Equatable {
        public let host: String
        public let port: Int
        public let keyType: String
        public let keyBlob: Data
        public let fingerprint: String
        public let status: HostKeyStatus

        public init(host: String, port: Int, keyType: String, keyBlob: Data, fingerprint: String, status: HostKeyStatus) {
            self.host = host; self.port = port; self.keyType = keyType; self.keyBlob = keyBlob
            self.fingerprint = fingerprint; self.status = status
        }
    }

    public struct Rejected: Error, CustomStringConvertible {
        public let observation: Observation
        public init(observation: Observation) { self.observation = observation }
        public var description: String {
            switch observation.status {
            case .mismatch(let expected):
                return "CHAVE DO SERVIDOR MUDOU (\(observation.fingerprint)); esperado \(expected.joined(separator: ", "))"
            case .unknown:
                return "host desconhecido (\(observation.keyType) \(observation.fingerprint)); rode com --accept-new para confiar"
            case .trusted:
                return "rejeitado"
            }
        }
    }

    let host: String
    let port: Int
    let knownHosts: KnownHosts
    let policy: TrustPolicy
    private let lock = NSLock()
    private var _observation: Observation?

    public init(host: String, port: Int, knownHosts: KnownHosts, policy: TrustPolicy) {
        self.host = host
        self.port = port
        self.knownHosts = knownHosts
        self.policy = policy
    }

    public var observation: Observation? { lock.withLock { _observation } }

    public func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let parts = String(openSSHPublicKey: hostKey).split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else {
            validationCompletePromise.fail(InvalidHostKeyFormat())
            return
        }
        let type = String(parts[0])
        let status = knownHosts.check(host: host, port: port, keyType: type, keyBlob: blob)
        let obs = Observation(host: host, port: port, keyType: type, keyBlob: blob, fingerprint: KnownHosts.fingerprint(blob), status: status)
        lock.withLock { _observation = obs }
        switch (status, policy) {
        case (.trusted, _), (.unknown, .acceptNew):
            validationCompletePromise.succeed(())
        default:
            validationCompletePromise.fail(Rejected(observation: obs))
        }
    }

    struct InvalidHostKeyFormat: Error {}
}
