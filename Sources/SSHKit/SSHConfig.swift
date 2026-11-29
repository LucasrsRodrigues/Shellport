import Foundation

/// Host resolvido a partir do ~/.ssh/config (subconjunto usado na Fase 0).
public struct ResolvedHost: Sendable, Equatable {
    public var alias: String
    public var hostname: String
    public var port: Int
    public var user: String
    public var identityFiles: [String]
    public var proxyJump: [String]
    /// true quando o config não define User e vale o usuário do Mac (como no OpenSSH).
    public var userIsDefault: Bool = false

    public init(alias: String, hostname: String, port: Int = 22, user: String, identityFiles: [String] = [], proxyJump: [String] = []) {
        self.alias = alias
        self.hostname = hostname
        self.port = port
        self.user = user
        self.identityFiles = identityFiles
        self.proxyJump = proxyJump
    }
}

/// Parser mínimo do formato ssh_config(5): Host, HostName, User, Port, IdentityFile, ProxyJump, Include.
/// Regra do OpenSSH: o primeiro valor encontrado para cada parâmetro vence (IdentityFile acumula).
public struct SSHConfig: Sendable {
    struct Block: Sendable {
        var patterns: [String]
        var options: [(key: String, value: String)]
    }

    var blocks: [Block]

    public init(contents: String, baseDirectory: URL = SSHConfig.defaultDirectory) {
        blocks = SSHConfig.parse(contents, baseDirectory: baseDirectory, depth: 0)
    }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
    }

    public static func loadDefault() throws -> SSHConfig {
        let url = defaultDirectory.appendingPathComponent("config")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return SSHConfig(contents: text)
    }

    /// Aliases concretos (sem curingas), na ordem do arquivo.
    public var aliases: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for block in blocks {
            for p in block.patterns where !p.contains("*") && !p.contains("?") && !p.hasPrefix("!") {
                if seen.insert(p).inserted { out.append(p) }
            }
        }
        return out
    }

    public func resolve(_ alias: String, defaultUser: String = NSUserName()) -> ResolvedHost {
        var values: [String: String] = [:]
        var identities: [String] = []
        for block in blocks where SSHConfig.matches(alias, patterns: block.patterns) {
            for (key, value) in block.options {
                if key == "identityfile" {
                    identities.append(SSHConfig.expandTilde(value))
                } else if values[key] == nil {
                    values[key] = value
                }
            }
        }
        let jumps = (values["proxyjump"].map { $0.lowercased() == "none" ? [] : $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } }) ?? []
        var host = ResolvedHost(
            alias: alias,
            hostname: values["hostname"] ?? alias,
            port: values["port"].flatMap(Int.init) ?? 22,
            user: values["user"] ?? defaultUser,
            identityFiles: identities,
            proxyJump: jumps
        )
        host.userIsDefault = values["user"] == nil
        return host
    }

    // MARK: - Parsing

    static func parse(_ text: String, baseDirectory: URL, depth: Int) -> [Block] {
        var blocks: [Block] = [Block(patterns: ["*"], options: [])] // opções antes do primeiro Host valem para todos
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let (key, value) = splitKeyValue(line) else { continue }
            switch key {
            case "host":
                blocks.append(Block(patterns: value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init), options: []))
            case "match":
                // Match não é suportado na Fase 0: bloco que nunca casa.
                blocks.append(Block(patterns: ["!*"], options: []))
            case "include" where depth < 8:
                for path in value.split(separator: " ") {
                    let expanded = expandTilde(String(path))
                    let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : baseDirectory.appendingPathComponent(expanded)
                    for file in glob(url.path) {
                        if let inner = try? String(contentsOfFile: file, encoding: .utf8) {
                            let included = parse(inner, baseDirectory: baseDirectory, depth: depth + 1)
                            // conteúdo incluído herda o bloco atual como escopo inicial
                            var first = included
                            if !first.isEmpty { first[0].patterns = blocks[blocks.count - 1].patterns }
                            blocks.append(contentsOf: first)
                        }
                    }
                }
            default:
                blocks[blocks.count - 1].options.append((key, unquote(value)))
            }
        }
        return blocks
    }

    static func splitKeyValue(_ line: String) -> (String, String)? {
        let scalars = Array(line)
        guard let sep = scalars.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { return nil }
        let key = String(scalars[..<sep]).lowercased()
        var rest = String(scalars[sep...]).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("=") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return rest.isEmpty ? nil : (key, rest)
    }

    static func unquote(_ s: String) -> String {
        s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") ? String(s.dropFirst().dropLast()) : s
    }

    public static func expandTilde(_ path: String) -> String {
        guard path.hasPrefix("~") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst()
    }

    static func matches(_ host: String, patterns: [String]) -> Bool {
        SSHPattern.matchesList(patterns, host)
    }

    static func glob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}
