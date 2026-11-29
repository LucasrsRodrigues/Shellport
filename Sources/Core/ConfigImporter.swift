import Foundation
import SSHKit
import Storage
import SwiftData

/// Um host encontrado no ~/.ssh/config, pronto para a tela de importação (Figma 10b).
public struct ImportCandidate: Identifiable, Sendable, Equatable {
    public var id: String { alias }
    public let alias: String
    public let hostname: String
    public let port: Int
    public let user: String
    public let identityFiles: [String]
    public let proxyJump: [String]
    /// O config não define User: vale o usuário do Mac (como no OpenSSH).
    public let userIsDefault: Bool
    /// Já existe um host com esse alias na biblioteca.
    public let alreadyImported: Bool
    /// Selecionado por padrão na tela de importação.
    public var suggested: Bool { !alreadyImported }

    /// Nome curto da primeira chave, para a coluna "Chave".
    public var keySummary: String {
        guard let first = identityFiles.first else { return "padrão (~/.ssh/id_*)" }
        return (first as NSString).abbreviatingWithTildeInPath + (identityFiles.count > 1 ? " +\(identityFiles.count - 1)" : "")
    }
}

public enum ConfigImporter {
    public static let groupName = "Importados do ~/.ssh/config"

    /// O ~/.ssh/config do usuário (para resolver ProxyJump que não está na biblioteca).
    public static func defaultConfig() -> SSHConfig? {
        try? SSHConfig.loadDefault()
    }

    /// Hosts concretos no ~/.ssh/config do usuário (0 se não houver arquivo).
    public static func defaultConfigHostCount() -> Int {
        (try? SSHConfig.loadDefault().aliases.count) ?? 0
    }

    public static func defaultCandidates(existingAliases: Set<String>) throws -> [ImportCandidate] {
        candidates(from: try SSHConfig.loadDefault(), existingAliases: existingAliases)
    }

    /// Lê o config e devolve os hosts concretos (curingas como `Host *` viram padrão, não host).
    public static func candidates(from config: SSHConfig, existingAliases: Set<String>) -> [ImportCandidate] {
        config.aliases.map { alias in
            let h = config.resolve(alias)
            return ImportCandidate(alias: alias, hostname: h.hostname, port: h.port, user: h.user,
                                   identityFiles: h.identityFiles, proxyJump: h.proxyJump,
                                   userIsDefault: h.userIsDefault, alreadyImported: existingAliases.contains(alias))
        }
    }

    /// Cria os hosts escolhidos num grupo próprio. Não duplica aliases que já existem.
    @discardableResult
    public static func apply(_ chosen: [ImportCandidate], into context: ModelContext) throws -> [HostRecord] {
        let existing = Set(try context.fetch(FetchDescriptor<HostRecord>()).map(\.alias))
        let fresh = chosen.filter { !existing.contains($0.alias) }
        guard !fresh.isEmpty else { return [] }

        let groupName = Self.groupName
        let group = try context.fetch(FetchDescriptor<GroupRecord>(predicate: #Predicate { $0.name == groupName })).first
            ?? { let g = GroupRecord(name: groupName, sortIndex: 1000, colorName: "gray"); context.insert(g); return g }()

        var created: [HostRecord] = []
        for c in fresh {
            let host = HostRecord(alias: c.alias, hostname: c.hostname, port: c.port, user: c.user,
                                  identityFiles: c.identityFiles, proxyJump: c.proxyJump,
                                  colorName: group.colorName, source: "ssh_config")
            host.group = group
            host.authMode = c.identityFiles.isEmpty ? AuthMode.agent.rawValue : AuthMode.key.rawValue
            context.insert(host)
            created.append(host)
        }
        try context.save()
        return created
    }
}
