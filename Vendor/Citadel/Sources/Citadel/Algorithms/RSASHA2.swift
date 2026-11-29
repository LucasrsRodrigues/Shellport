import CCryptoBoringSSL
import Crypto
import Foundation
import NIO
import NIOSSH

// RFC 8332: assinaturas RSA com SHA-2 (rsa-sha2-256 / rsa-sha2-512) para autenticação de usuário.
//
// O blob da chave pública continua sendo do tipo "ssh-rsa"; muda só o nome do algoritmo no
// SSH_MSG_USERAUTH_REQUEST e o tipo da assinatura. O OpenSSH 8.8+ recusa o "ssh-rsa" (SHA-1),
// que é o único que o Citadel implementava.

/// Hash usado por uma assinatura RSA SHA-2.
public protocol RSASHA2Hash: Sendable {
    /// Nome do algoritmo (RFC 8332), ex.: "rsa-sha2-512".
    static var algorithmName: String { get }
    static var nid: Int32 { get }
    static func digest<D: DataProtocol>(_ data: D) -> [UInt8]
}

public enum RSASHA256: RSASHA2Hash {
    public static var algorithmName: String { "rsa-sha2-256" }
    public static var nid: Int32 { NID_sha256 }
    public static func digest<D: DataProtocol>(_ data: D) -> [UInt8] { Array(SHA256.hash(data: data)) }
}

public enum RSASHA512: RSASHA2Hash {
    public static var algorithmName: String { "rsa-sha2-512" }
    public static var nid: Int32 { NID_sha512 }
    public static func digest<D: DataProtocol>(_ data: D) -> [UInt8] { Array(SHA512.hash(data: data)) }
}

extension Insecure.RSA {
    /// Chave pública "ssh-rsa" que se autentica como rsa-sha2-256/512.
    public final class SHA2PublicKey<Hash: RSASHA2Hash>: NIOSSHPublicKeyProtocol, NIOSSHPublicKeyAuthenticationAlgorithm, @unchecked Sendable {
        public static var publicKeyPrefix: String { "ssh-rsa" }
        public var authenticationAlgorithmName: String { Hash.algorithmName }

        let base: PublicKey

        init(base: PublicKey) {
            self.base = base
        }

        public var rawRepresentation: Data { base.rawRepresentation }

        public func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
            // Usada só do lado do cliente para assinar; a verificação fica com o servidor.
            false
        }

        public func write(to buffer: inout ByteBuffer) -> Int {
            base.write(to: &buffer)
        }

        public static func read(from buffer: inout ByteBuffer) throws -> SHA2PublicKey<Hash> {
            SHA2PublicKey(base: try PublicKey.read(from: &buffer))
        }
    }

    public struct SHA2Signature<Hash: RSASHA2Hash>: NIOSSHSignatureProtocol {
        public static var signaturePrefix: String { Hash.algorithmName }
        public let rawRepresentation: Data

        public init<D: DataProtocol>(rawRepresentation: D) {
            self.rawRepresentation = Data(rawRepresentation)
        }

        public func write(to buffer: inout ByteBuffer) -> Int {
            buffer.writeSSHString(rawRepresentation)
        }

        public static func read(from buffer: inout ByteBuffer) throws -> SHA2Signature<Hash> {
            guard let inner = buffer.readSSHBuffer() else { throw RSAError(message: "Invalid signature format") }
            return SHA2Signature(rawRepresentation: inner.getData(at: 0, length: inner.readableBytes)!)
        }
    }

    /// Chave privada RSA que assina com SHA-256 ou SHA-512 (PKCS#1 v1.5), como o OpenSSH moderno espera.
    public final class SHA2PrivateKey<Hash: RSASHA2Hash>: NIOSSHPrivateKeyProtocol, @unchecked Sendable {
        public static var keyPrefix: String { Hash.algorithmName }

        let base: PrivateKey
        let _publicKey: SHA2PublicKey<Hash>

        public init(_ base: PrivateKey) {
            self.base = base
            self._publicKey = SHA2PublicKey(base: base._publicKey)
        }

        public var publicKey: NIOSSHPublicKeyProtocol { _publicKey }

        public func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
            let context = CCryptoBoringSSL_RSA_new()
            defer { CCryptoBoringSSL_RSA_free(context) }

            // Cópias: RSA_free libera os BIGNUMs que receber.
            let modulus = CCryptoBoringSSL_BN_new()!
            let publicExponent = CCryptoBoringSSL_BN_new()!
            let privateExponent = CCryptoBoringSSL_BN_new()!
            CCryptoBoringSSL_BN_copy(modulus, base._publicKey.modulus)
            CCryptoBoringSSL_BN_copy(publicExponent, base._publicKey.publicExponent)
            CCryptoBoringSSL_BN_copy(privateExponent, base.privateExponent)
            guard CCryptoBoringSSL_RSA_set0_key(context, modulus, publicExponent, privateExponent) == 1 else {
                throw CitadelError.signingError
            }

            let digest = Hash.digest(data)
            let capacity = Int(CCryptoBoringSSL_RSA_size(context))
            var out = [UInt8](repeating: 0, count: capacity)
            var outLength: UInt32 = UInt32(capacity)
            guard CCryptoBoringSSL_RSA_sign(Hash.nid, digest, digest.count, &out, &outLength, context) == 1 else {
                throw CitadelError.signingError
            }
            return SHA2Signature<Hash>(rawRepresentation: out.prefix(Int(outLength)))
        }
    }
}

extension SSHAuthenticationMethod {
    /// Autenticação RSA com SHA-2 (RFC 8332). Prefira esta à `.rsa`, que usa SHA-1.
    public static func rsaSHA2(
        username: String,
        privateKey: Insecure.RSA.PrivateKey,
        hash: any RSASHA2Hash.Type = RSASHA512.self
    ) -> SSHAuthenticationMethod {
        let key: NIOSSHPrivateKey = ObjectIdentifier(hash) == ObjectIdentifier(RSASHA256.self)
            ? NIOSSHPrivateKey(custom: Insecure.RSA.SHA2PrivateKey<RSASHA256>(privateKey))
            : NIOSSHPrivateKey(custom: Insecure.RSA.SHA2PrivateKey<RSASHA512>(privateKey))
        return .custom(SingleOfferDelegate(offer: .init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key)))))
    }
}

/// Delegate que faz uma oferta e depois desiste (devolve nil).
final class SingleOfferDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private var offer: NIOSSHUserAuthenticationOffer?

    init(offer: NIOSSHUserAuthenticationOffer) {
        self.offer = offer
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey), let offer else {
            nextChallengePromise.succeed(nil)
            return
        }
        self.offer = nil
        nextChallengePromise.succeed(offer)
    }
}
