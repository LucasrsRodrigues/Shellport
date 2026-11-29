import Foundation
import Storage

/// Busca do atalho global (Figma 19b): hosts e, abaixo, ações (ligar túnel, rodar snippet).
public enum Launcher {
    public enum Action: Equatable, Sendable {
        /// Ligar (ou desligar) um túnel salvo.
        case tunnel(UUID)
        /// Rodar um snippet num host (abre o terminal e executa).
        case snippet(snippetID: UUID, hostID: UUID)
    }

    public struct Results: Equatable {
        public var hosts: [UUID]
        public var actions: [Action]
        public var count: Int { hosts.count + actions.count }
    }

    public static let maxHosts = 6

    /// - Túneis: o nome bate com o texto, ou o túnel é de um dos hosts encontrados (máx. 2).
    /// - Snippets: no primeiro host encontrado, os que batem com o texto ou, sem nenhum,
    ///   o usado mais recentemente (máx. 2). Snippets com variável sem valor padrão ficam de fora.
    @MainActor
    public static func search(_ query: String, hosts: [HostRecord], tunnels: [TunnelRecord], snippets: [SnippetRecord]) -> Results {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let found = Array(QuickSearch.rank(q, hosts: hosts).prefix(maxHosts))
        guard !q.isEmpty else { return Results(hosts: found.map(\.id), actions: []) }
        let foundIDs = Set(found.prefix(3).map(\.id))
        let liveHosts = Set(hosts.map(\.id))

        var actions: [Action] = []
        let tunnelHits = tunnels.filter { t in
            liveHosts.contains(t.hostID) && (t.name.lowercased().contains(q) || foundIDs.contains(t.hostID))
        }
        .sorted { a, b in
            let an = a.name.lowercased().contains(q), bn = b.name.lowercased().contains(q)
            return an != bn ? an : a.name < b.name
        }
        actions += tunnelHits.prefix(2).map { .tunnel($0.id) }

        if let top = found.first {
            let runnable = snippets.filter { SnippetTemplate.render($0.command, values: $0.defaults).missing.isEmpty }
            let matching = runnable.filter { ($0.name + " " + $0.command).lowercased().contains(q) }
            let picked = matching.isEmpty
                ? Array(runnable.filter { $0.lastUsedAt != nil }.sorted { $0.lastUsedAt! > $1.lastUsedAt! }.prefix(1))
                : Array(matching.prefix(2))
            actions += picked.map { .snippet(snippetID: $0.id, hostID: top.id) }
        }
        return Results(hosts: found.map(\.id), actions: actions)
    }

    /// Rodar direto ou só colocar no prompt: snippets que pedem confirmação, e qualquer um
    /// em host de produção (sem a liberação), vão para o prompt sem Enter.
    @MainActor
    public static func runsImmediately(_ snippet: SnippetRecord, on host: HostRecord) -> Bool {
        if snippet.requiresConfirmation { return false }
        if ProductionCheck.isProduction(host) && !snippet.allowProductionWithoutWarning { return false }
        return true
    }

    /// Favoritos na ordem dos atalhos ⌃⌥1…9.
    @MainActor
    public static func favorites(_ hosts: [HostRecord]) -> [HostRecord] {
        Array(hosts.filter(\.isFavorite).sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }.prefix(9))
    }
}
