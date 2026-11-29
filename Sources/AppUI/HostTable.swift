import Core
import DesignSystem
import Storage
import SwiftUI

/// Visualização em lista (Figma 09): tabela ordenável; duplo clique ou ↩ conecta.
struct HostTable: View {
    let hosts: [HostRecord]
    @Binding var selection: Set<UUID>
    let connect: (HostRecord) -> Void
    @Environment(AppServices.self) private var services
    @State private var sortOrder = [KeyPathComparator(\HostRow.name)]

    struct HostRow: Identifiable {
        let id: UUID
        let name: String
        let address: String
        let group: String
        let tag: (String, TagColor)?
        let lastAccess: Date
        let lastAccessText: String
        let isFavorite: Bool
        let status: HostStatus
        let latencyMs: Int
        let latencyText: String
        let record: HostRecord
    }

    private var rows: [HostRow] {
        hosts.map { h in
            let t = h.tags?.sorted { $0.name < $1.name }.first
            return HostRow(id: h.id, name: h.alias, address: h.address, group: h.group?.name ?? "—",
                           tag: t.map { ($0.name, TagColor(rawValue: $0.colorName) ?? .gray) },
                           lastAccess: h.lastConnectedAt ?? .distantPast,
                           lastAccessText: h.lastConnectedAt.map { CardMapper.relative.localizedString(for: $0, relativeTo: Date()) } ?? "nunca",
                           isFavorite: h.isFavorite, status: services.status(for: h.id),
                           latencyMs: services.monitor.statuses[h.id]?.result.latencyMilliseconds ?? Int.max,
                           latencyText: services.latency(for: h.id) ?? "—", record: h)
        }
        .sorted(using: sortOrder)
    }

    var body: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Nome", value: \.name) { r in
                HStack(spacing: DS.Space.s) {
                    StatusDot(r.status)
                    Text(r.name).fontWeight(.medium)
                    if r.isFavorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                }
            }
            .width(min: 140, ideal: 190)
            TableColumn("Endereço", value: \.address) { r in Text(r.address).font(DS.Mono.small).foregroundStyle(DS.Label.secondary) }
            TableColumn("Tag") { r in if let t = r.tag { TagChip(t.0, color: t.1) } }
                .width(90)
            TableColumn("Grupo", value: \.group)
                .width(min: 90, ideal: 120)
            TableColumn("Latência", value: \.latencyMs) { r in Text(r.latencyText).foregroundStyle(DS.Label.secondary).monospacedDigit() }
                .width(70)
            TableColumn("Último acesso", value: \.lastAccess) { r in Text(r.lastAccessText).foregroundStyle(DS.Label.secondary) }
                .width(110)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let h = hosts.first(where: { $0.id == id }) {
                HostContextMenu(host: h) { connect(h) }
            }
        } primaryAction: { ids in
            // Duplo clique ou ↩ na linha.
            for id in ids { if let h = hosts.first(where: { $0.id == id }) { connect(h) } }
        }
    }
}
