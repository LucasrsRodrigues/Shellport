import AppKit
import SwiftUI

// Tokens do Figma (arquivo "SSH Client macOS — MVP", coleções Color e Dimension).
// Regra: o que tem equivalente no sistema usa o sistema (texto, separador, destaque),
// para acompanhar acessibilidade e a cor de destaque escolhida pelo usuário.
// O resto vem do Figma, com valor claro/escuro resolvido pelo colorScheme do SwiftUI.

/// Cor com variante clara e escura, resolvida pelo `colorScheme` do ambiente.
public struct DSColor: ShapeStyle, Sendable {
    let light: Color
    let dark: Color

    init(_ light: UInt32, _ lightAlpha: Double = 1, dark: UInt32, _ darkAlpha: Double = 1) {
        self.light = Color(hex: light, alpha: lightAlpha)
        self.dark = Color(hex: dark, alpha: darkAlpha)
    }

    public func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        (environment.colorScheme == .dark ? dark : light).resolve(in: environment)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

public enum DS {
    // MARK: Fundos
    public enum Background {
        public static let window = DSColor(0xFFFFFF, dark: 0x1E1E1E)
        public static let content = DSColor(0xF7F7F8, dark: 0x232325)
        public static let sidebar = DSColor(0xEEEDF1, dark: 0x2B2A2E)
        public static let toolbar = DSColor(0xF6F6F7, dark: 0x2A2A2C)
        public static let card = DSColor(0xFFFFFF, dark: 0x2C2C2E)
        public static let elevated = DSColor(0xFFFFFF, dark: 0x313133)
        public static let overlay = DSColor(0x000000, 0.18, dark: 0x000000, 0.45)
    }

    // MARK: Preenchimentos
    public enum Fill {
        public static let control = DSColor(0x000000, 0.05, dark: 0xFFFFFF, 0.08)
        public static let hover = DSColor(0x000000, 0.04, dark: 0xFFFFFF, 0.06)
        public static let selected = DSColor(0x000000, 0.08, dark: 0xFFFFFF, 0.11)
    }

    // MARK: Texto e linhas (sistema)
    public enum Label {
        public static let primary = Color(nsColor: .labelColor)
        public static let secondary = Color(nsColor: .secondaryLabelColor)
        public static let tertiary = Color(nsColor: .tertiaryLabelColor)
    }

    public static let separator = Color(nsColor: .separatorColor)
    public static let accent = Color.accentColor

    // MARK: Status do host
    public enum Status {
        public static let online = DSColor(0x28CD41, dark: 0x32D74B)
        public static let offline = DSColor(0xFF3B30, dark: 0xFF453A)
        public static let warning = DSColor(0xFF9500, dark: 0xFF9F0A)
        public static let unknown = DSColor(0x8E8E93, dark: 0x8E8E93)
    }

    // MARK: Espaçamento e raios (coleção Dimension)
    public enum Space {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 6
        public static let m: CGFloat = 8
        public static let l: CGFloat = 12
        public static let xl: CGFloat = 16
        public static let xxl: CGFloat = 20
        public static let xxxl: CGFloat = 24
    }

    public enum Radius {
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 6
        public static let md: CGFloat = 8
        public static let lg: CGFloat = 12
    }

    // MARK: Tipografia
    // Os estilos "macOS/*" do Figma são os tamanhos da fonte do sistema no macOS
    // (Body 13, Callout 12, Subheadline 11, Footnote 10, Title 3 15…), então usamos os estilos nativos.
    public enum Mono {
        public static let small = Font.system(size: 11, design: .monospaced)
        public static let body = Font.system(size: 13, design: .monospaced)
    }
}

/// Cores de tag/grupo (tag/* no Figma). O valor `rawValue` é o que vai para o banco.
public enum TagColor: String, CaseIterable, Sendable, Codable {
    case blue, green, orange, purple, pink, teal, gray

    public var color: DSColor {
        switch self {
        case .blue: DSColor(0x007AFF, dark: 0x0A84FF)
        case .green: DSColor(0x28A745, dark: 0x32D74B)
        case .orange: DSColor(0xF08A00, dark: 0xFF9F0A)
        case .purple: DSColor(0xAF52DE, dark: 0xBF5AF2)
        case .pink: DSColor(0xFF2D55, dark: 0xFF375F)
        case .teal: DSColor(0x0E9DB5, dark: 0x40C8E0)
        case .gray: DSColor(0x8E8E93, dark: 0x98989D)
        }
    }

    /// Fundo suave (tag/*-soft): 14% no claro, 22% no escuro.
    public var soft: DSColor {
        switch self {
        case .blue: DSColor(0x007AFF, 0.14, dark: 0x0A84FF, 0.22)
        case .green: DSColor(0x28A745, 0.14, dark: 0x32D74B, 0.22)
        case .orange: DSColor(0xF08A00, 0.14, dark: 0xFF9F0A, 0.22)
        case .purple: DSColor(0xAF52DE, 0.14, dark: 0xBF5AF2, 0.22)
        case .pink: DSColor(0xFF2D55, 0.14, dark: 0xFF375F, 0.22)
        case .teal: DSColor(0x0E9DB5, 0.14, dark: 0x40C8E0, 0.22)
        case .gray: DSColor(0x8E8E93, 0.14, dark: 0x98989D, 0.22)
        }
    }

    public var displayName: String {
        switch self {
        case .blue: "Azul"
        case .green: "Verde"
        case .orange: "Laranja"
        case .purple: "Roxo"
        case .pink: "Rosa"
        case .teal: "Turquesa"
        case .gray: "Cinza"
        }
    }
}
