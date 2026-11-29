import Foundation
import Storage

/// Como o host se autentica (segmentado "Senha | Chave | Agente" do inspector, Figma 03).
public enum AuthMode: String, CaseIterable, Sendable {
    /// Chaves do ssh-agent e as padrão do ~/.ssh (como o OpenSSH sem IdentityFile).
    case agent
    /// Só as chaves escolhidas (IdentitiesOnly).
    case key
    /// Senha guardada no Keychain (as chaves ainda são tentadas antes).
    case password

    public var label: String {
        switch self {
        case .agent: "Agente"
        case .key: "Chave"
        case .password: "Senha"
        }
    }
}

extension HostRecord {
    public var auth: AuthMode {
        get { AuthMode(rawValue: authMode) ?? .agent }
        set { authMode = newValue.rawValue }
    }
}

/// Problemas que impedem conectar (mostrados no inspector; o rascunho é salvo mesmo assim).
public enum HostValidation {
    public struct Issue: Equatable, Sendable {
        public let field: String
        public let message: String
    }

    public static func issues(alias: String, hostname: String, port: Int, user: String, otherAliases: Set<String>) -> [Issue] {
        var out: [Issue] = []
        let trimmed = alias.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { out.append(.init(field: "alias", message: "Dê um nome ao host.")) }
        else if trimmed.contains(where: \.isWhitespace) { out.append(.init(field: "alias", message: "O nome não pode ter espaços (é usado como alias no ~/.ssh/config).")) }
        else if otherAliases.contains(trimmed) { out.append(.init(field: "alias", message: "Já existe um host com esse nome.")) }
        if hostname.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.init(field: "hostname", message: "Informe o endereço ou IP.")) }
        if !(1...65535).contains(port) { out.append(.init(field: "port", message: "Porta entre 1 e 65535.")) }
        if user.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.init(field: "user", message: "Informe o usuário.")) }
        return out
    }

    /// Nome livre para um host novo: "novo-host", "novo-host-2"…
    public static func freshAlias(_ base: String = "novo-host", taken: Set<String>) -> String {
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}

/// Chaves privadas em ~/.ssh, para o seletor "Chave" do inspector.
public enum KeyDiscovery {
    public struct KeyFile: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public let path: String
        public let type: String
        public var name: String { (path as NSString).lastPathComponent }
    }

    public static func privateKeys(in directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")) -> [KeyFile] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        return files.compactMap { url -> KeyFile? in
            guard url.pathExtension != "pub",
                  let handle = try? FileHandle(forReadingFrom: url),
                  let head = try? handle.read(upToCount: 64), (try? handle.close()) != nil,
                  let text = String(data: head, encoding: .utf8) else { return nil }
            let type: String
            if text.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY") {
                // O tipo está no .pub ao lado, se houver.
                let pub = (try? String(contentsOf: url.appendingPathExtension("pub"), encoding: .utf8))?.split(separator: " ").first
                type = pub.map(String.init) ?? "openssh"
            } else if text.hasPrefix("-----BEGIN RSA PRIVATE KEY") || text.hasPrefix("-----BEGIN EC PRIVATE KEY") {
                type = "pem (converter)"
            } else {
                return nil
            }
            return KeyFile(path: url.path, type: type)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Busca rápida ⌘K (Figma 02): pontua por prefixo, palavra e subsequência; recentes desempatam.
public enum QuickSearch {
    public struct Hit: Sendable, Equatable {
        public let hostID: UUID
        public let score: Int
    }

    public static func rank(_ query: String, hosts: [HostRecord], now: Date = Date()) -> [HostRecord] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let scored: [(HostRecord, Int)] = hosts.compactMap { h in
            if q.isEmpty {
                // Sem texto: recentes primeiro, depois favoritos.
                let recency = h.lastConnectedAt.map { max(0, 1_000_000 - Int(now.timeIntervalSince($0) / 60)) } ?? 0
                return (h, recency + (h.isFavorite ? 500 : 0))
            }
            guard let s = score(q, host: h) else { return nil }
            let recencyBonus = h.lastConnectedAt.map { now.timeIntervalSince($0) < 86_400 * 7 ? 5 : 0 } ?? 0
            return (h, s + recencyBonus + (h.isFavorite ? 3 : 0))
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.alias < $1.0.alias }.map(\.0)
    }

    static func score(_ q: String, host: HostRecord) -> Int? {
        let alias = host.alias.lowercased()
        let fields = [host.hostname, host.user, host.group?.name ?? ""].map { $0.lowercased() } + (host.tags ?? []).map { $0.name.lowercased() }
        if alias == q { return 100 }
        if alias.hasPrefix(q) { return 80 }
        // Começo de um pedaço do alias: "api" em "prod-api-01".
        if alias.split(whereSeparator: { "-_.".contains($0) }).contains(where: { $0.hasPrefix(q) }) { return 60 }
        if alias.contains(q) { return 50 }
        if fields.contains(where: { $0.contains(q) }) { return 30 }
        if isSubsequence(q, of: alias) { return 10 } // "pa1" em "prod-api-01"
        return nil
    }

    static func isSubsequence(_ q: String, of s: String) -> Bool {
        var it = s.makeIterator()
        return q.allSatisfy { c in
            while let x = it.next() { if x == c { return true } }
            return false
        }
    }
}
