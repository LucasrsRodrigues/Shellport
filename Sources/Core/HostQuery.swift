import Foundation
import Storage

/// Filtros da barra lateral (Figma 01: Todos, Favoritos, Recentes, grupos, tags).
public enum LibraryFilter: Hashable, Sendable {
    case all
    case favorites
    case recents
    case group(UUID)
    case tag(UUID)
    /// Não filtra hosts: abre a tela de chaves (07).
    case keys
    /// Não filtra hosts: abre a biblioteca de snippets (12).
    case snippets
    /// Não filtra hosts: abre a lista de túneis (15).
    case tunnels
}

public enum HostQuery {
    /// Hosts conectados nos últimos 14 dias contam como recentes.
    public static let recentWindow: TimeInterval = 14 * 24 * 3600

    public static func apply(_ filter: LibraryFilter, search: String, to hosts: [HostRecord], now: Date = Date()) -> [HostRecord] {
        let tokens = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        var result = hosts.filter { host in
            switch filter {
            case .all: true
            case .favorites: host.isFavorite
            case .recents: host.lastConnectedAt.map { now.timeIntervalSince($0) < recentWindow } ?? false
            case .group(let id): host.group?.id == id
            case .tag(let id): host.tags?.contains { $0.id == id } ?? false
            case .keys, .snippets, .tunnels: false
            }
        }
        if !tokens.isEmpty {
            // Cada palavra digitada precisa aparecer em algum campo (alias, endereço, grupo ou tags).
            result = result.filter { host in
                let haystack = ([host.alias, host.hostname, host.user, host.group?.name ?? ""] + (host.tags ?? []).map(\.name))
                    .joined(separator: " ").lowercased()
                return tokens.allSatisfy { haystack.contains($0) }
            }
        }
        if filter == .recents {
            return result.sorted { ($0.lastConnectedAt ?? .distantPast) > ($1.lastConnectedAt ?? .distantPast) }
        }
        return result.sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
    }

    /// Agrupa para a grade: grupos na ordem de `sortIndex`, hosts sem grupo por último.
    public static func sections(_ hosts: [HostRecord]) -> [(title: String, hosts: [HostRecord])] {
        let grouped = Dictionary(grouping: hosts) { $0.group?.id }
        var out: [(String, Int, [HostRecord])] = grouped.compactMap { id, items in
            guard id != nil, let g = items.first?.group else { return nil }
            return (g.name, g.sortIndex, items)
        }
        out.sort { ($0.1, $0.0) < ($1.1, $1.0) }
        var sections = out.map { (title: $0.0, hosts: $0.2) }
        if let loose = grouped[nil], !loose.isEmpty { sections.append((title: "Sem grupo", hosts: loose)) }
        return sections
    }
}
