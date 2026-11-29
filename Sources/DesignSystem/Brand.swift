import SwiftUI

// Marca do Shellport (Figma, página "🏷 Marca — Shellport"): uma escotilha ("port")
// com o prompt do terminal ("shell") dentro. Mesmas medidas do Figma, numa tela de 1024.

private extension Color {
    init(_ hex: UInt32) { self.init(hex: hex) }
}

/// Ícone do app desenhado em vetor. `size` é o lado do quadro (1024 no Figma).
public struct ShellportIcon: View {
    let size: CGFloat
    public init(size: CGFloat = 1024) { self.size = size }

    public var body: some View {
        let k = size / 1024
        ZStack(alignment: .topLeading) {
            // Squircle na grade de ícones do macOS (824 com margem de 100).
            RoundedRectangle(cornerRadius: 185 * k, style: .continuous)
                .fill(LinearGradient(colors: [Color(0x2563EB), Color(0x0B1B4D)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 824 * k, height: 824 * k)
                .shadow(color: .black.opacity(0.3), radius: 14 * k, y: 12 * k)
                .offset(x: 100 * k, y: 100 * k)
            // Anel metálico.
            Circle()
                .fill(LinearGradient(colors: [Color(0xF8FAFC), Color(0x94A3B8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 600 * k, height: 600 * k)
                .offset(x: 212 * k, y: 212 * k)
            // Oito parafusos no meio do anel.
            ForEach(0..<8, id: \.self) { i in
                let a = Double(i) * .pi / 4 - .pi / 2
                Circle()
                    .fill(LinearGradient(colors: [Color(0xCBD5E1), Color(0x475569)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 34 * k, height: 34 * k)
                    .offset(x: (512 + 267.5 * cos(a) - 17) * k, y: (512 + 267.5 * sin(a) - 17) * k)
            }
            // Vidro escuro.
            Circle()
                .fill(LinearGradient(colors: [Color(0x1E3A5F), Color(0x020617)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Circle().strokeBorder(Color(0x0F172A), lineWidth: 6 * k))
                .frame(width: 470 * k, height: 470 * k)
                .offset(x: 277 * k, y: 277 * k)
            // Prompt ">_".
            Path { p in
                p.move(to: CGPoint(x: 387 * k, y: 422 * k))
                p.addLine(to: CGPoint(x: 477 * k, y: 502 * k))
                p.addLine(to: CGPoint(x: 387 * k, y: 582 * k))
            }
            .stroke(Color(0x5EEAD4), style: StrokeStyle(lineWidth: 44 * k, lineCap: .round, lineJoin: .round))
            RoundedRectangle(cornerRadius: 20 * k)
                .fill(Color(0x5EEAD4))
                .frame(width: 120 * k, height: 40 * k)
                .offset(x: 527 * k, y: 562 * k)
            // Reflexo no vidro.
            Ellipse()
                .fill(Color.white.opacity(0.06))
                .frame(width: 300 * k, height: 150 * k)
                .rotationEffect(.degrees(25))
                .offset(x: 330 * k, y: 300 * k)
        }
        .frame(width: size, height: size, alignment: .topLeading)
    }
}

/// Banner do README e prévia social do GitHub (1280×640).
public struct ShellportBanner: View {
    public init() {}
    public var body: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Color(0x0B1B4D), Color(0x1D4ED8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 0) {
                ShellportIcon(size: 1024 * 0.36)
                    .padding(.leading, 96)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Shellport").font(.system(size: 104, weight: .bold)).tracking(-2).foregroundStyle(.white)
                    Text("Cliente SSH nativo para macOS").font(.system(size: 38)).foregroundStyle(Color(0xCBD5E1)).padding(.top, 6)
                    Text("Terminal · SFTP · Túneis · Snippets · Secure Enclave")
                        .font(.system(size: 24, weight: .medium)).foregroundStyle(Color(0x5EEAD4)).padding(.top, 30)
                }
                .padding(.leading, 35)
            }
        }
        .frame(width: 1280, height: 640)
    }
}

/// Fundo da janela do .dmg (660×400, Figma "Fundo do .dmg (claro e escuro)"). Os ícones ficam em
/// (165,190) e (495,190), com 128 pt; o Finder desenha os ícones e os nomes por cima.
/// O Finder não troca o fundo pelo modo do sistema e escreve os nomes em preto (claro) ou branco
/// (escuro): por isso um azul médio, com contraste para os dois (preto ≈ 4,8:1, branco ≈ 4,3:1).
public struct ShellportDMGBackground: View {
    public init() {}
    public var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(hex: 0x4F7CC0), Color(hex: 0x4A78BE)], startPoint: .top, endPoint: .bottom)
            Text("Arraste o Shellport para Aplicativos")
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 660).offset(y: 44)
            Path { p in
                p.move(to: CGPoint(x: 269, y: 190)); p.addLine(to: CGPoint(x: 389, y: 190))
                p.move(to: CGPoint(x: 369, y: 172)); p.addLine(to: CGPoint(x: 391, y: 190)); p.addLine(to: CGPoint(x: 369, y: 208))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            Text("Na primeira abertura: Ajustes do Sistema → Privacidade e Segurança → Abrir Mesmo Assim")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                .frame(width: 660).offset(y: 336)
            LinearGradient(colors: [Color(hex: 0x0B1B4D), Color(hex: 0x5EEAD4)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 660, height: 6).offset(y: 394)
        }
        .frame(width: 660, height: 400, alignment: .topLeading)
    }
}
