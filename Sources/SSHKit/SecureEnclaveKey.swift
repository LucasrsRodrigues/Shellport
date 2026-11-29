import CryptoKit
import Foundation
import NIOSSH
import Security

/// Chaves no Secure Enclave (v2, Figma 17). A chave privada nasce no chip e nunca sai dele:
/// o CryptoKit devolve um blob cifrado pelo próprio chip, que só este Mac consegue usar.
/// O app guarda esse blob num texto próprio (abaixo), no Keychain, como as outras chaves.
public enum SecureEnclaveKey {
    static let begin = "-----BEGIN SSH CLIENT SECURE ENCLAVE KEY-----"
    static let end = "-----END SSH CLIENT SECURE ENCLAVE KEY-----"

    public static var isAvailable: Bool { SecureEnclave.isAvailable }

    public static func isSecureEnclave(_ text: String) -> Bool { text.hasPrefix(begin) }

    public enum SEError: Error, CustomStringConvertible {
        case unavailable
        case accessControl
        case malformed
        public var description: String {
            switch self {
            case .unavailable: "este Mac não tem Secure Enclave"
            case .accessControl: "não consegui configurar o Touch ID da chave"
            case .malformed: "chave do Secure Enclave ilegível"
            }
        }
    }

    /// Gera no chip. Com `requireUserPresence`, cada assinatura pede Touch ID (ou a senha do Mac).
    public static func generate(requireUserPresence: Bool, comment: String) throws -> KeyGenerator.Generated {
        guard isAvailable else { throw SEError.unavailable }
        let flags: SecAccessControlCreateFlags = requireUserPresence ? [.privateKeyUsage, .userPresence] : [.privateKeyUsage]
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else {
            throw SEError.accessControl
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        let pub = publicBlob(key.publicKey)
        let text = [begin,
                    "Public: " + pub.base64EncodedString(),
                    "Comment: " + comment,
                    key.dataRepresentation.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]),
                    end, ""].joined(separator: "\n")
        return KeyGenerator.Generated(kind: .ecdsaP256, privateKey: text, publicBlob: pub, comment: comment)
    }

    static func publicBlob(_ key: P256.Signing.PublicKey) -> Data {
        var w = SSHWire(); w.string("ecdsa-sha2-nistp256"); w.string("nistp256"); w.string(key.x963Representation)
        return w.data
    }

    /// Lê o texto: (blob público, blob do chip).
    static func parse(_ text: String) -> (publicBlob: Data, keyBlob: Data)? {
        guard isSecureEnclave(text) else { return nil }
        var pub: Data?
        var body = ""
        for line in text.split(separator: "\n") {
            if line.hasPrefix("-----") || line.hasPrefix("Comment: ") { continue }
            if line.hasPrefix("Public: ") { pub = Data(base64Encoded: String(line.dropFirst(8))); continue }
            body += line
        }
        guard let pub, let blob = Data(base64Encoded: body) else { return nil }
        return (pub, blob)
    }

    static func load(_ text: String, label: String) throws -> LoadedKey {
        guard let (_, blob) = parse(text) else { throw SEError.malformed }
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
        return LoadedKey(path: label, kind: "ecdsa-sha2-nistp256", privateKey: NIOSSHPrivateKey(secureEnclaveP256Key: key))
    }
}
