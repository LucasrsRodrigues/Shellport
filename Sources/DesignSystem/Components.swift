import SwiftUI

// Componentes do Figma (página 🧩 Componentes). Ícones: SF Symbols, equivalentes aos do Figma.

/// Etiqueta colorida (componente "Tag").
public struct TagChip: View {
    let label: String
    let color: TagColor

    public init(_ label: String, color: TagColor) {
        self.label = label
        self.color = color
    }

    public var body: some View {
        Text(label)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(color.color)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 1)
            .background(color.soft, in: RoundedRectangle(cornerRadius: DS.Radius.xs))
    }
}

public enum HostStatus: Sendable, Equatable {
    case online, offline, connecting, unknown

    var style: DSColor {
        switch self {
        case .online: DS.Status.online
        case .offline: DS.Status.offline
        case .connecting: DS.Status.warning
        case .unknown: DS.Status.unknown
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .online: "online"
        case .offline: "offline"
        case .connecting: "conectando"
        case .unknown: "status desconhecido"
        }
    }
}

/// Ponto de status (componente "Status Dot").
public struct StatusDot: View {
    let status: HostStatus
    public init(_ status: HostStatus) { self.status = status }

    public var body: some View {
        Circle().fill(status.style).frame(width: 8, height: 8)
            .accessibilityLabel(status.accessibilityLabel)
    }
}

/// Ícone do host em um quadrado arredondado com a cor do grupo (o "tile" do card).
public struct HostTile: View {
    let systemImage: String
    let color: TagColor
    let size: CGFloat

    public init(systemImage: String, color: TagColor, size: CGFloat = 34) {
        self.systemImage = systemImage
        self.color = color
        self.size = size
    }

    public var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.47, weight: .medium))
            .foregroundStyle(color.color)
            .frame(width: size, height: size)
            .background(color.soft, in: RoundedRectangle(cornerRadius: size * 0.24))
    }
}

/// Dados exibidos num card; a tela converte do modelo do banco para isto.
public struct HostCardModel: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var address: String
    public var tag: (label: String, color: TagColor)?
    public var color: TagColor
    public var systemImage: String
    public var status: HostStatus
    public var latency: String?
    public var lastAccess: String
    public var isFavorite: Bool

    public init(id: UUID, name: String, address: String, tag: (label: String, color: TagColor)? = nil, color: TagColor,
                systemImage: String = "server.rack", status: HostStatus = .unknown, latency: String? = nil,
                lastAccess: String, isFavorite: Bool = false) {
        self.id = id; self.name = name; self.address = address; self.tag = tag; self.color = color
        self.systemImage = systemImage; self.status = status; self.latency = latency
        self.lastAccess = lastAccess; self.isFavorite = isFavorite
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.name == b.name && a.address == b.address && a.tag?.label == b.tag?.label
            && a.tag?.color == b.tag?.color && a.color == b.color && a.status == b.status
            && a.latency == b.latency && a.lastAccess == b.lastAccess && a.isFavorite == b.isFavorite
    }
}

/// Card de host (componente "Host Card"): Default, Hover e Selected.
public struct HostCard: View {
    let model: HostCardModel
    let isSelected: Bool
    @State private var hovering = false

    public init(_ model: HostCardModel, isSelected: Bool = false) {
        self.model = model
        self.isSelected = isSelected
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(spacing: 10) {
                HostTile(systemImage: model.systemImage, color: model.color)
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    HStack(spacing: DS.Space.xs) {
                        Text(model.name).font(.headline).lineLimit(1)
                        if model.isFavorite {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                                .accessibilityLabel("favorito")
                        }
                    }
                    Text(model.address).font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: DS.Space.xs)
                if let latency = model.latency {
                    Text(latency).font(.footnote).foregroundStyle(DS.Label.tertiary)
                }
                StatusDot(model.status)
            }
            HStack(spacing: DS.Space.s) {
                if let tag = model.tag { TagChip(tag.label, color: tag.color) }
                Spacer()
                Label(model.lastAccess, systemImage: "clock")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote)
                    .foregroundStyle(DS.Label.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, DS.Space.l)
        .background(DS.Background.card, in: RoundedRectangle(cornerRadius: DS.Radius.lg))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.lg)
                .strokeBorder(isSelected ? AnyShapeStyle(DS.accent) : AnyShapeStyle(DS.separator), lineWidth: isSelected ? 2 : 1)
        }
        .shadow(color: .black.opacity(hovering ? 0.10 : 0.05), radius: hovering ? 6 : 1, y: hovering ? 4 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Atalho em caixinha (⌘K, ⌘N…).
public struct KeyCap: View {
    let keys: String
    public init(_ keys: String) { self.keys = keys }

    public var body: some View {
        Text(keys)
            .font(.callout)
            .foregroundStyle(DS.Label.secondary)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xxs)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(DS.separator))
    }
}
