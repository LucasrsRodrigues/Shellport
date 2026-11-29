import Foundation
import NIO
import NIOSSH

// Chaves "remotas": o NIOSSH vê uma chave customizada, mas quem assina é o ssh-agent.
// O tipo do blob e o da assinatura vêm de `AgentKeyKind`. Não registramos esses tipos no
// NIOSSH (registro só serve para *ler* chaves de terceiros), então não há conflito com os
// tipos nativos de mesmo nome (ssh-ed25519, ecdsa-*).

public protocol AgentKeyKind: Sendable {
    /// Tipo do blob da chave pública, ex.: "ssh-ed25519", "ssh-rsa".
    static var publicKeyPrefix: String { get }
    /// Algoritmo da assinatura / da autenticação, ex.: "ssh-ed25519", "rsa-sha2-512".
    static var signaturePrefix: String { get }
    /// Flags do SSH2_AGENTC_SIGN_REQUEST (pedem SHA-2 para RSA).
    static var signFlags: UInt32 { get }
}

public enum AgentEd25519: AgentKeyKind {
    public static var publicKeyPrefix: String { "ssh-ed25519" }
    public static var signaturePrefix: String { "ssh-ed25519" }
    public static var signFlags: UInt32 { 0 }
}
public enum AgentECDSAP256: AgentKeyKind {
    public static var publicKeyPrefix: String { "ecdsa-sha2-nistp256" }
    public static var signaturePrefix: String { "ecdsa-sha2-nistp256" }
    public static var signFlags: UInt32 { 0 }
}
public enum AgentECDSAP384: AgentKeyKind {
    public static var publicKeyPrefix: String { "ecdsa-sha2-nistp384" }
    public static var signaturePrefix: String { "ecdsa-sha2-nistp384" }
    public static var signFlags: UInt32 { 0 }
}
public enum AgentECDSAP521: AgentKeyKind {
    public static var publicKeyPrefix: String { "ecdsa-sha2-nistp521" }
    public static var signaturePrefix: String { "ecdsa-sha2-nistp521" }
    public static var signFlags: UInt32 { 0 }
}
public enum AgentRSASHA512: AgentKeyKind {
    public static var publicKeyPrefix: String { "ssh-rsa" }
    public static var signaturePrefix: String { "rsa-sha2-512" }
    public static var signFlags: UInt32 { SSHAgentClient.flagRSASHA512 }
}
public enum AgentRSASHA256: AgentKeyKind {
    public static var publicKeyPrefix: String { "ssh-rsa" }
    public static var signaturePrefix: String { "rsa-sha2-256" }
    public static var signFlags: UInt32 { SSHAgentClient.flagRSASHA256 }
}

public final class AgentPublicKey<Kind: AgentKeyKind>: NIOSSHPublicKeyProtocol, NIOSSHPublicKeyAuthenticationAlgorithm, @unchecked Sendable {
    public static var publicKeyPrefix: String { Kind.publicKeyPrefix }
    public var authenticationAlgorithmName: String { Kind.signaturePrefix }

    /// Blob completo (com o tipo na frente), como o agent devolve.
    let blob: Data
    /// Blob sem o tipo: o NIOSSH escreve o tipo e depois chama `write(to:)`.
    let body: Data

    init(blob: Data) throws {
        var buf = ByteBuffer(bytes: blob)
        guard let type = buf.readSSHBuffer(),
              String(buffer: type) == Kind.publicKeyPrefix else {
            throw SSHAgentError.malformedResponse
        }
        self.blob = blob
        self.body = buf.readData(length: buf.readableBytes) ?? Data()
    }

    public var rawRepresentation: Data { body }

    public func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool { false }

    public func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeBytes(body)
    }

    public static func read(from buffer: inout ByteBuffer) throws -> AgentPublicKey<Kind> {
        throw CitadelError.unsupported
    }
}

public struct AgentSignature<Kind: AgentKeyKind>: NIOSSHSignatureProtocol {
    public static var signaturePrefix: String { Kind.signaturePrefix }
    public let rawRepresentation: Data

    public func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeSSHString(rawRepresentation)
    }

    public static func read(from buffer: inout ByteBuffer) throws -> AgentSignature<Kind> {
        throw CitadelError.unsupported
    }
}

public final class AgentPrivateKey<Kind: AgentKeyKind>: NIOSSHPrivateKeyProtocol, @unchecked Sendable {
    public static var keyPrefix: String { Kind.signaturePrefix }

    let agent: SSHAgentClient
    let _publicKey: AgentPublicKey<Kind>

    init(agent: SSHAgentClient, identity: SSHAgentIdentity) throws {
        self.agent = agent
        self._publicKey = try AgentPublicKey(blob: identity.blob)
    }

    public var publicKey: NIOSSHPublicKeyProtocol { _publicKey }

    public func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        let (type, sig) = try agent.sign(blob: _publicKey.blob, data: Data(data), flags: Kind.signFlags)
        guard type == Kind.signaturePrefix else {
            throw SSHAgentError.unexpectedSignatureType(expected: Kind.signaturePrefix, got: type)
        }
        return AgentSignature<Kind>(rawRepresentation: sig)
    }
}

extension SSHAgentIdentity {
    /// Chave utilizável pelo NIOSSH, ou nil para tipos não suportados (sk-*, certificados, DSA).
    public func privateKey(using agent: SSHAgentClient) -> NIOSSHPrivateKey? {
        switch keyType {
        case "ssh-ed25519": return try? NIOSSHPrivateKey(custom: AgentPrivateKey<AgentEd25519>(agent: agent, identity: self))
        case "ecdsa-sha2-nistp256": return try? NIOSSHPrivateKey(custom: AgentPrivateKey<AgentECDSAP256>(agent: agent, identity: self))
        case "ecdsa-sha2-nistp384": return try? NIOSSHPrivateKey(custom: AgentPrivateKey<AgentECDSAP384>(agent: agent, identity: self))
        case "ecdsa-sha2-nistp521": return try? NIOSSHPrivateKey(custom: AgentPrivateKey<AgentECDSAP521>(agent: agent, identity: self))
        case "ssh-rsa": return try? NIOSSHPrivateKey(custom: AgentPrivateKey<AgentRSASHA512>(agent: agent, identity: self))
        default: return nil
        }
    }
}

/// Oferece, no mesmo handshake, cada identidade do agent (na ordem do agent).
public final class SSHAgentAuthenticationDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    public let username: String
    private var pending: [(SSHAgentIdentity, NIOSSHPrivateKey)]
    private let lock = NSLock()
    public private(set) var offered: [SSHAgentIdentity] = []

    /// - Parameter only: se informado, só oferece identidades cujo blob esteja nesta lista
    ///   (equivalente ao IdentitiesOnly + IdentityFile do OpenSSH).
    public init(username: String, agent: SSHAgentClient, only: Set<Data>? = nil) throws {
        self.username = username
        let ids = try agent.identities().filter { only == nil || only!.contains($0.blob) }
        self.pending = ids.compactMap { id in id.privateKey(using: agent).map { (id, $0) } }
    }

    public var offeredSnapshot: [SSHAgentIdentity] { lock.withLock { offered } }

    public func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        lock.lock()
        guard availableMethods.contains(.publicKey), !pending.isEmpty else {
            lock.unlock()
            nextChallengePromise.succeed(nil)
            return
        }
        let (identity, key) = pending.removeFirst()
        offered.append(identity)
        lock.unlock()
        nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

extension SSHAuthenticationMethod {
    /// Autentica com as chaves do ssh-agent (SSH_AUTH_SOCK), todas no mesmo handshake.
    public static func agent(username: String, agent: SSHAgentClient? = .fromEnvironment()) throws -> SSHAuthenticationMethod {
        guard let agent else { throw SSHAgentError.noSocket }
        return .custom(try SSHAgentAuthenticationDelegate(username: username, agent: agent))
    }
}
