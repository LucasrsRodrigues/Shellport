import Citadel
import Crypto
import Foundation
import NIOSSH

/// Chave privada carregada em memória, pronta para autenticação.
public struct LoadedKey: @unchecked Sendable {
    public let path: String
    public let kind: String          // "ssh-ed25519", "rsa-sha2-512", "ecdsa-sha2-nistp256"
    public let privateKey: NIOSSHPrivateKey
    /// Para RSA: a mesma chave assinando com "ssh-rsa" (SHA-1), só para servidores antigos.
    public var legacyFallback: NIOSSHPrivateKey? = nil
}

public enum KeyLoadError: Error, CustomStringConvertible, Equatable {
    case unreadable(String)
    case needsPassphrase(String)
    case unsupported(path: String, reason: String)

    public var description: String {
        switch self {
        case .unreadable(let p): return "não foi possível ler \(p)"
        case .needsPassphrase(let p): return "\(p) tem passphrase e nenhuma foi informada"
        case .unsupported(let p, let r): return "\(p): \(r)"
        }
    }
}

/// Lê chaves no formato do OpenSSH. Ed25519 e RSA via Citadel (com ou sem passphrase);
/// ECDSA P-256 sem passphrase via parser próprio (o Citadel 0.12 não lê ECDSA).
public enum KeyLoader {
    /// Blob da chave pública lido do arquivo .pub ao lado da privada (para não oferecer duas vezes
    /// uma chave que o agent já tem, nem pedir a passphrase dela à toa).
    public static func publicBlob(forPrivateKeyAt path: String) -> Data? {
        guard let text = try? String(contentsOfFile: path + ".pub", encoding: .utf8) else { return nil }
        let parts = text.split(separator: " ")
        return parts.count >= 2 ? Data(base64Encoded: String(parts[1])) : nil
    }

    public static let defaultIdentityFiles = ["id_ed25519", "id_ecdsa", "id_rsa"].map {
        SSHConfig.defaultDirectory.appendingPathComponent($0).path
    }

    public static func load(path: String, passphrase: (String) -> String?) throws -> LoadedKey {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw KeyLoadError.unreadable(path) }
        return try load(text: text, label: path, passphrase: passphrase)
    }

    /// Informações públicas de uma chave privada OpenSSH, sem precisar da passphrase
    /// (o container guarda a chave pública em claro).
    public struct KeyInfo: Sendable, Equatable {
        public let type: String
        public let publicBlob: Data
        public let encrypted: Bool
        public var fingerprint: String { KnownHosts.fingerprint(publicBlob) }
        public func openSSHPublicKey(comment: String) -> String {
            "\(type) \(publicBlob.base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)")
        }
    }

    public static func inspect(text: String) -> KeyInfo? {
        if let se = SecureEnclaveKey.parse(text) {
            return KeyInfo(type: "ecdsa-sha2-nistp256", publicBlob: se.publicBlob, encrypted: false)
        }
        guard let blob = OpenSSHKeyBlob(pem: text) else { return nil }
        return KeyInfo(type: blob.keyType, publicBlob: blob.publicBlob, encrypted: blob.encrypted)
    }

    /// Carrega de um texto em memória (chave guardada no Keychain: nunca vai para o disco).
    /// `label` aparece nos relatórios e no pedido de passphrase.
    public static func load(text: String, label path: String, passphrase: (String) -> String?) throws -> LoadedKey {
        if SecureEnclaveKey.isSecureEnclave(text) { return try SecureEnclaveKey.load(text, label: path) }
        if text.contains("BEGIN RSA PRIVATE KEY") || text.contains("BEGIN EC PRIVATE KEY") || text.contains("BEGIN PRIVATE KEY") {
            throw KeyLoadError.unsupported(path: path, reason: "formato PEM antigo; converta com ssh-keygen -p -f <arquivo> (gera formato OpenSSH)")
        }
        guard let blob = OpenSSHKeyBlob(pem: text) else {
            throw KeyLoadError.unsupported(path: path, reason: "não é uma chave privada OpenSSH")
        }
        var decryption: Data?
        if blob.encrypted {
            guard let pass = passphrase(path) else { throw KeyLoadError.needsPassphrase(path) }
            decryption = Data(pass.utf8)
        }
        switch blob.keyType {
        case "ssh-ed25519":
            let key = try Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: decryption)
            return LoadedKey(path: path, kind: blob.keyType, privateKey: NIOSSHPrivateKey(ed25519Key: key))
        case "ssh-rsa":
            let key = try Insecure.RSA.PrivateKey(sshRsa: text, decryptionKey: decryption)
            // RFC 8332: rsa-sha2-512 primeiro; "ssh-rsa" (SHA-1) só como reserva para servidores antigos.
            return LoadedKey(
                path: path,
                kind: "rsa-sha2-512",
                privateKey: NIOSSHPrivateKey(custom: Insecure.RSA.SHA2PrivateKey<RSASHA512>(key)),
                legacyFallback: NIOSSHPrivateKey(custom: key)
            )
        case "ecdsa-sha2-nistp256":
            guard !blob.encrypted else {
                throw KeyLoadError.unsupported(path: path, reason: "ECDSA com passphrase ainda não suportado na Fase 0")
            }
            let key = try blob.p256PrivateKey()
            return LoadedKey(path: path, kind: blob.keyType, privateKey: NIOSSHPrivateKey(p256Key: key))
        default:
            throw KeyLoadError.unsupported(path: path, reason: "tipo \(blob.keyType) não suportado")
        }
    }
}

/// Leitura do container "openssh-key-v1" (só o necessário para detectar tipo/cifra e extrair ECDSA).
struct OpenSSHKeyBlob {
    let cipher: String
    let keyType: String
    let publicBlob: Data
    let privateSection: Data
    var encrypted: Bool { cipher != "none" }

    init?(pem: String) {
        let body = pem.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let data = Data(base64Encoded: body) else { return nil }
        var r = Reader(data)
        let magic = Data("openssh-key-v1\0".utf8)
        guard r.take(magic.count) == magic,
              let cipher = r.string(), r.string() != nil, r.bytes() != nil, // kdfname, kdfoptions
              let n = r.uint32(), n >= 1,
              let pub = r.bytes(), let priv = r.bytes() else { return nil }
        var pr = Reader(pub)
        guard let type = pr.string() else { return nil }
        self.cipher = cipher
        self.keyType = type
        self.publicBlob = pub
        self.privateSection = priv
    }

    func p256PrivateKey() throws -> P256.Signing.PrivateKey {
        var r = Reader(privateSection)
        guard let c1 = r.uint32(), let c2 = r.uint32(), c1 == c2,
              r.string() == "ecdsa-sha2-nistp256", r.string() == "nistp256",
              r.bytes() != nil, var d = r.bytes() else {
            throw KeyLoadError.unsupported(path: "", reason: "ECDSA P-256 malformada")
        }
        while d.count > 32, d.first == 0 { d.removeFirst() }
        if d.count < 32 { d = Data(repeating: 0, count: 32 - d.count) + d }
        return try P256.Signing.PrivateKey(rawRepresentation: d)
    }
}

struct Reader {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = Data(data)
        self.offset = 0
    }

    mutating func take(_ n: Int) -> Data? {
        guard n >= 0, offset + n <= data.count else { return nil }
        defer { offset += n }
        return data.subdata(in: offset..<(offset + n))
    }

    mutating func uint32() -> UInt32? {
        take(4).map { $0.reduce(0) { ($0 << 8) | UInt32($1) } }
    }

    mutating func bytes() -> Data? {
        guard let n = uint32() else { return nil }
        return take(Int(n))
    }

    mutating func string() -> String? {
        bytes().flatMap { String(data: $0, encoding: .utf8) }
    }
}
