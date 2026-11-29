import Crypto
import Foundation

/// Resultado de conferir a chave do servidor contra o ~/.ssh/known_hosts.
public enum HostKeyStatus: Sendable, Equatable {
    case trusted
    case unknown
    /// A chave mudou: fingerprints esperados (do arquivo) para o mesmo tipo de chave.
    case mismatch(expected: [String])
}

/// Leitura do known_hosts do OpenSSH, incluindo entradas com hash (|1|salt|hash).
public struct KnownHosts: Sendable {
    struct Entry: Sendable {
        var patterns: [String]   // hosts em claro (podem ter curinga)
        var hashed: (salt: Data, hash: Data)?
        var keyType: String
        var keyBlob: Data
        var revoked: Bool
    }

    var entries: [Entry]

    public init(contents: String) {
        entries = contents.components(separatedBy: .newlines).compactMap(KnownHosts.parseLine)
    }

    public static var defaultURL: URL {
        SSHConfig.defaultDirectory.appendingPathComponent("known_hosts")
    }

    public static func loadDefault() -> KnownHosts {
        KnownHosts(contents: (try? String(contentsOf: defaultURL, encoding: .utf8)) ?? "")
    }

    /// Nome usado no known_hosts: "host" na porta 22, "[host]:porta" nas outras.
    public static func hostKey(_ host: String, port: Int) -> String {
        port == 22 ? host : "[\(host)]:\(port)"
    }

    public func check(host: String, port: Int, keyType: String, keyBlob: Data) -> HostKeyStatus {
        let name = KnownHosts.hostKey(host, port: port)
        let candidates = entries.filter { $0.matches(name) }
        if candidates.contains(where: { $0.revoked && $0.keyBlob == keyBlob }) {
            return .mismatch(expected: [])
        }
        if candidates.contains(where: { !$0.revoked && $0.keyType == keyType && $0.keyBlob == keyBlob }) {
            return .trusted
        }
        let sameType = candidates.filter { !$0.revoked && $0.keyType == keyType }
        if !sameType.isEmpty {
            return .mismatch(expected: sameType.map { KnownHosts.fingerprint($0.keyBlob) })
        }
        return .unknown
    }

    /// Cópia com uma chave a mais (confiança só nesta execução, sem gravar).
    public func adding(host: String, port: Int, keyType: String, keyBlob: Data) -> KnownHosts {
        var copy = self
        if let e = KnownHosts.parseLine(KnownHosts.line(host: host, port: port, keyType: keyType, keyBlob: keyBlob)) {
            copy.entries.append(e)
        }
        return copy
    }

    /// Acrescenta a chave ao arquivo known_hosts (cria com permissão 0600 se não existir), como o OpenSSH faz.
    public static func append(host: String, port: Int, keyType: String, keyBlob: Data, to url: URL = KnownHosts.defaultURL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forUpdating: url) // leitura + escrita: confere o último byte
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var text = line(host: host, port: port, keyType: keyType, keyBlob: keyBlob) + "\n"
        if end > 0 {
            // Garante que a linha nova não grude na última se o arquivo não terminar com \n.
            try handle.seek(toOffset: end - 1)
            if handle.readData(ofLength: 1) != Data("\n".utf8) { text = "\n" + text }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: Data(text.utf8))
    }

    /// Linha no formato do OpenSSH para gravar no known_hosts (sem hash).
    public static func line(host: String, port: Int, keyType: String, keyBlob: Data) -> String {
        "\(hostKey(host, port: port)) \(keyType) \(keyBlob.base64EncodedString())"
    }

    /// Fingerprint no formato do `ssh-keygen -l`: SHA256:<base64 sem padding>.
    public static func fingerprint(_ blob: Data) -> String {
        let digest = Data(SHA256.hash(data: blob))
        return "SHA256:" + digest.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    static func parseLine(_ raw: String) -> Entry? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { return nil }
        var fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        var revoked = false
        if let first = fields.first, first.hasPrefix("@") {
            if first == "@revoked" { revoked = true } else { return nil } // @cert-authority fica para depois
            fields.removeFirst()
        }
        guard fields.count >= 3, let blob = Data(base64Encoded: fields[2]) else { return nil }
        let hostField = fields[0]
        if hostField.hasPrefix("|1|") {
            let parts = hostField.split(separator: "|")
            guard parts.count == 3, let salt = Data(base64Encoded: String(parts[1])), let hash = Data(base64Encoded: String(parts[2])) else { return nil }
            return Entry(patterns: [], hashed: (salt, hash), keyType: fields[1], keyBlob: blob, revoked: revoked)
        }
        return Entry(patterns: hostField.split(separator: ",").map(String.init), hashed: nil, keyType: fields[1], keyBlob: blob, revoked: revoked)
    }
}

extension KnownHosts.Entry {
    func matches(_ name: String) -> Bool {
        if let hashed {
            let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(name.utf8), using: SymmetricKey(data: hashed.salt))
            return Data(mac) == hashed.hash
        }
        return SSHPattern.matchesList(patterns, name)
    }
}
