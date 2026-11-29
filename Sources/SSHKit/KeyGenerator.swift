import CCitadelBcrypt
import CommonCrypto
import Crypto
import Foundation
import Security

/// Gera chaves novas e escreve no formato do OpenSSH ("openssh-key-v1"), o mesmo do ssh-keygen.
/// Com passphrase: bcrypt_pbkdf (16 rodadas) + aes256-ctr, como o ssh-keygen faz por padrão.
public enum KeyGenerator {
    public enum Kind: String, CaseIterable, Sendable {
        case ed25519, ecdsaP256, rsa4096

        public var sshType: String {
            switch self {
            case .ed25519: "ssh-ed25519"
            case .ecdsaP256: "ecdsa-sha2-nistp256"
            case .rsa4096: "ssh-rsa"
            }
        }
    }

    public struct Generated: Sendable {
        public let kind: Kind
        /// Chave privada em texto (PEM do OpenSSH).
        public let privateKey: String
        /// Blob público (o que vai em authorized_keys, em base64).
        public let publicBlob: Data
        public let comment: String
        public var fingerprint: String { KnownHosts.fingerprint(publicBlob) }
        public var publicKeyLine: String {
            "\(kind.sshType) \(publicBlob.base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)")
        }
    }

    public enum GenerateError: Error, CustomStringConvertible {
        case rsa(String)
        case crypto
        public var description: String {
            switch self {
            case .rsa(let m): "não consegui gerar a chave RSA: \(m)"
            case .crypto: "falha ao cifrar a chave"
            }
        }
    }

    /// Gera a chave. RSA 4096 leva cerca de um segundo: chame fora da main.
    public static func generate(_ kind: Kind, comment: String, passphrase: String? = nil) throws -> Generated {
        let (pub, priv) = try material(kind)
        let text = try serialize(kind: kind, publicBlob: pub, privateFields: priv, comment: comment, passphrase: passphrase)
        return Generated(kind: kind, privateKey: text, publicBlob: pub, comment: comment)
    }

    /// Reescreve a mesma chave com outra proteção (ex.: a cópia cifrada para ~/.ssh).
    public static func reencode(_ g: Generated, passphrase: String?) throws -> String {
        guard let fields = privateFields(of: g.privateKey) else { throw GenerateError.crypto }
        return try serialize(kind: g.kind, publicBlob: g.publicBlob, privateFields: fields, comment: g.comment, passphrase: passphrase)
    }

    // MARK: Material

    /// (blob público, campos privados sem o tipo e sem o comentário)
    static func material(_ kind: Kind) throws -> (Data, Data) {
        switch kind {
        case .ed25519:
            let k = Curve25519.Signing.PrivateKey()
            let pub = k.publicKey.rawRepresentation
            var blob = SSHWire(); blob.string("ssh-ed25519"); blob.string(pub)
            var priv = SSHWire(); priv.string(pub); priv.string(k.rawRepresentation + pub)
            return (blob.data, priv.data)
        case .ecdsaP256:
            let k = P256.Signing.PrivateKey()
            let q = k.publicKey.x963Representation
            var blob = SSHWire(); blob.string("ecdsa-sha2-nistp256"); blob.string("nistp256"); blob.string(q)
            var priv = SSHWire(); priv.string("nistp256"); priv.string(q); priv.mpint(k.rawRepresentation)
            return (blob.data, priv.data)
        case .rsa4096:
            let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 4096]
            var err: Unmanaged<CFError>?
            guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err),
                  let der = SecKeyCopyExternalRepresentation(key, &err) as Data? else {
                throw GenerateError.rsa(err.map { "\($0.takeRetainedValue())" } ?? "?")
            }
            // PKCS#1: versão, n, e, d, p, q, dp, dq, qinv
            guard let ints = DER.integers(inSequence: der), ints.count >= 9 else { throw GenerateError.rsa("DER inesperado") }
            let (n, e, d, p, q, iqmp) = (ints[1], ints[2], ints[3], ints[4], ints[5], ints[8])
            var blob = SSHWire(); blob.string("ssh-rsa"); blob.mpint(e); blob.mpint(n)
            var priv = SSHWire(); priv.mpint(n); priv.mpint(e); priv.mpint(d); priv.mpint(iqmp); priv.mpint(p); priv.mpint(q)
            return (blob.data, priv.data)
        }
    }

    // MARK: Formato openssh-key-v1

    static let rounds: UInt32 = 16

    static func serialize(kind: Kind, publicBlob: Data, privateFields: Data, comment: String, passphrase: String?) throws -> String {
        let encrypt = !(passphrase ?? "").isEmpty
        let blockSize = encrypt ? 16 : 8
        var inner = SSHWire()
        let check = UInt32.random(in: .min ... .max)
        inner.uint32(check); inner.uint32(check)
        inner.string(kind.sshType)
        inner.raw(privateFields)
        inner.string(comment)
        var pad: UInt8 = 1
        while inner.data.count % blockSize != 0 { inner.raw(Data([pad])); pad += 1 }

        var body = inner.data
        var kdfOptions = Data()
        if encrypt, let passphrase {
            var salt = Data(count: 16)
            _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
            var opts = SSHWire(); opts.string(salt); opts.uint32(rounds)
            kdfOptions = opts.data
            let keyIV = try bcryptPBKDF(passphrase, salt: salt, length: 48, rounds: rounds)
            body = try aes256ctr(body, key: keyIV.prefix(32), iv: keyIV.suffix(16))
        }

        var out = SSHWire()
        out.raw(Data("openssh-key-v1".utf8) + Data([0]))
        out.string(encrypt ? "aes256-ctr" : "none")
        out.string(encrypt ? "bcrypt" : "none")
        out.string(kdfOptions)
        out.uint32(1)
        out.string(publicBlob)
        out.string(body)
        let b64 = out.data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(b64)\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    /// Campos privados de uma chave gerada aqui (sem cifra), para reescrever com passphrase.
    static func privateFields(of pem: String) -> Data? {
        let b64 = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let all = Data(base64Encoded: b64) else { return nil }
        var r = SSHReader(all.dropFirst(15))
        guard r.string() == Data("none".utf8), r.string() != nil, r.string() != nil, r.uint32() == 1,
              r.string() != nil, let body = r.string() else { return nil }
        var b = SSHReader(body)
        guard b.uint32() != nil, b.uint32() != nil, let type = b.string() else { return nil }
        let start = b.offset
        // Os campos vão até o comentário: o último string antes do preenchimento.
        var fields = SSHReader(body)
        fields.offset = start
        let count: Int
        switch String(decoding: type, as: UTF8.self) {
        case "ssh-ed25519": count = 2
        case "ecdsa-sha2-nistp256": count = 3
        case "ssh-rsa": count = 6
        default: return nil
        }
        for _ in 0..<count { guard fields.string() != nil else { return nil } }
        return Data(body[body.startIndex + start ..< body.startIndex + fields.offset])
    }

    // MARK: Cripto

    private static let sha512Ready: Bool = {
        citadel_set_crypto_hash_sha512 { output, input, length in
            guard let output, let input else { return }
            let digest = SHA512.hash(data: UnsafeRawBufferPointer(start: input, count: Int(length)))
            digest.withUnsafeBytes { output.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: 64) }
        }
        return true
    }()

    static func bcryptPBKDF(_ pass: String, salt: Data, length: Int, rounds: UInt32) throws -> Data {
        _ = sha512Ready
        let p = Array(pass.utf8)
        var out = [UInt8](repeating: 0, count: length)
        let rc = salt.withUnsafeBytes { s in
            citadel_bcrypt_pbkdf(p, p.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count, &out, length, rounds)
        }
        guard rc == 0 else { throw GenerateError.crypto }
        return Data(out)
    }

    static func aes256ctr(_ data: Data, key: Data, iv: Data) throws -> Data {
        var ref: CCCryptorRef?
        let created = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { i in
                CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                                        i.baseAddress, k.baseAddress, 32, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &ref)
            }
        }
        guard created == kCCSuccess, let ref else { throw GenerateError.crypto }
        defer { CCCryptorRelease(ref) }
        var out = Data(count: data.count)
        var moved = 0
        let st = data.withUnsafeBytes { d in
            out.withUnsafeMutableBytes { o in CCCryptorUpdate(ref, d.baseAddress, data.count, o.baseAddress, data.count, &moved) }
        }
        guard st == kCCSuccess, moved == data.count else { throw GenerateError.crypto }
        return out
    }
}

// MARK: - Apoio

/// Escrita no formato de fio do SSH (RFC 4251).
struct SSHWire {
    var data = Data()
    mutating func uint32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func string(_ s: String) { string(Data(s.utf8)) }
    mutating func string(_ d: Data) { uint32(UInt32(d.count)); data.append(d) }
    mutating func raw(_ d: Data) { data.append(d) }
    /// Inteiro positivo: sem zeros à esquerda, com um 0x00 se o bit alto estiver ligado.
    mutating func mpint(_ bytes: Data) {
        var b = bytes.drop { $0 == 0 }
        if let first = b.first, first & 0x80 != 0 { b = Data([0]) + b }
        string(Data(b))
    }
}

struct SSHReader {
    let data: Data
    var offset = 0
    init(_ d: Data) { data = Data(d) }
    mutating func uint32() -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let v = data[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        offset += 4
        return v
    }
    mutating func string() -> Data? {
        guard let n = uint32(), offset + Int(n) <= data.count else { return nil }
        defer { offset += Int(n) }
        return data[offset..<offset + Int(n)]
    }
}

/// O mínimo de DER para ler a RSAPrivateKey (PKCS#1) que o Security devolve.
enum DER {
    static func integers(inSequence der: Data) -> [Data]? {
        var i = der.startIndex
        func length() -> Int? {
            guard i < der.endIndex else { return nil }
            let first = der[i]; i += 1
            if first & 0x80 == 0 { return Int(first) }
            let n = Int(first & 0x7F)
            guard n <= 4, i + n <= der.endIndex else { return nil }
            let v = der[i..<i + n].reduce(0) { $0 << 8 | Int($1) }
            i += n
            return v
        }
        guard i < der.endIndex, der[i] == 0x30 else { return nil }
        i += 1
        guard length() != nil else { return nil }
        var out: [Data] = []
        while i < der.endIndex, der[i] == 0x02 {
            i += 1
            guard let n = length(), i + n <= der.endIndex else { return nil }
            out.append(Data(der[i..<i + n]))
            i += n
        }
        return out
    }
}
