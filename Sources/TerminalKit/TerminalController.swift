import AppKit
import SwiftTerm
import SwiftUI

/// Preferências do terminal (Ajustes → Terminal; também no menu Visualizar).
public struct TerminalPreferences: Equatable, Sendable {
    public enum Scheme: String, CaseIterable, Sendable {
        case automatic, light, dark, contrast
        public var label: String {
            switch self {
            case .automatic: "Automático"
            case .light: "Claro"
            case .dark: "Escuro"
            case .contrast: "Alto contraste"
            }
        }
    }

    public var scheme: Scheme = .automatic
    public var fontSize: CGFloat = 13
    /// Nome PostScript da fonte; vazio = JetBrains Mono (Nerd Font) se instalada, senão a mono do sistema.
    public var fontName: String = ""

    public static let fontSizes: ClosedRange<CGFloat> = 9...28

    public init(scheme: Scheme = .automatic, fontSize: CGFloat = 13, fontName: String = "") {
        self.scheme = scheme; self.fontSize = fontSize; self.fontName = fontName
    }

    public var font: NSFont {
        let size = min(max(fontSize, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        if !fontName.isEmpty, let f = NSFont(name: fontName, size: size) { return f }
        return NSFont(name: "JetBrainsMonoNerdFont-Regular", size: size)
            ?? NSFont(name: "JetBrainsMono-Regular", size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    // Persistência simples em UserDefaults.
    public static func load(_ d: UserDefaults = .standard) -> TerminalPreferences {
        TerminalPreferences(
            scheme: Scheme(rawValue: d.string(forKey: "terminal.scheme") ?? "") ?? .automatic,
            fontSize: d.object(forKey: "terminal.fontSize") as? CGFloat ?? 13,
            fontName: d.string(forKey: "terminal.fontName") ?? "")
    }

    public func save(_ d: UserDefaults = .standard) {
        d.set(scheme.rawValue, forKey: "terminal.scheme")
        d.set(Double(fontSize), forKey: "terminal.fontSize")
        d.set(fontName, forKey: "terminal.fontName")
    }
}

/// Tema do terminal (tokens terminal/* do Figma). Fundo e texto são cores dinâmicas (claro/escuro);
/// a paleta ANSI é reinstalada quando a aparência muda.
public struct TerminalTheme: Sendable {
    public static let figma = TerminalTheme()

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    var background: NSColor { Self.dynamic(0xFCFCFC, 0x151517) }
    var foreground: NSColor { Self.dynamic(0x1D1D1F, 0xE5E5E7) }
    var cursor: NSColor { .controlAccentColor }
    var selection: NSColor { NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5) }

    /// 16 cores ANSI: 0–7 normais, 8–15 brilhantes. Verde/azul/amarelo/vermelho/magenta vêm do Figma.
    func ansi(dark: Bool) -> [SwiftTerm.Color] {
        let light: [UInt32] = [0x1D1D1F, 0xD1242F, 0x1F9D3A, 0xB58400, 0x1F6FEB, 0xA03FCF, 0x0E9DB5, 0xC7C7CC,
                               0x86868B, 0xFF3B30, 0x28A745, 0xD99A00, 0x3B82F6, 0xBF5AF2, 0x40C8E0, 0xFFFFFF]
        let darkP: [UInt32] = [0x2C2C2E, 0xFF6B6B, 0x5AD16F, 0xE5C07B, 0x6CB6FF, 0xD58CFF, 0x40C8E0, 0xC7C7CC,
                               0x7C7C82, 0xFF8A8A, 0x7EE08F, 0xF2D49B, 0x93C9FF, 0xE3AEFF, 0x7FDCEB, 0xFFFFFF]
        return (dark ? darkP : light).map { hex in
            SwiftTerm.Color(red8: UInt16((hex >> 16) & 0xFF), green8: UInt16((hex >> 8) & 0xFF), blue8: UInt16(hex & 0xFF))
        }
    }
}

/// TerminalView que reaplica o tema quando o sistema troca entre claro e escuro.
/// As cores são resolvidas para a aparência atual e aplicadas como cores fixas: o SwiftTerm guarda
/// as cores já resolvidas, então cores dinâmicas não acompanham a troca sozinhas.
public final class ThemedTerminalView: TerminalView {
    var theme = TerminalTheme.figma

    var contrast = false
    /// Chamado quando o usuário clica no terminal (para saber qual painel está ativo).
    /// O SwiftTerm não deixa sobrescrever becomeFirstResponder, então usamos um reconhecedor de clique
    /// que não atrapalha seleção nem mouse do programa remoto.
    var onFocus: (() -> Void)? {
        didSet {
            guard focusRecognizer == nil else { return }
            let r = NSClickGestureRecognizer(target: self, action: #selector(clicked))
            r.delaysPrimaryMouseButtonEvents = false
            addGestureRecognizer(r)
            focusRecognizer = r
        }
    }
    private var focusRecognizer: NSClickGestureRecognizer?

    @objc private func clicked() { onFocus?() }

    func applyTheme() {
        let appearance = effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if contrast {
            nativeBackgroundColor = .black
            nativeForegroundColor = .white
            caretColor = NSColor(srgbRed: 1, green: 0.84, blue: 0, alpha: 1)
            selectedTextBackgroundColor = NSColor(srgbRed: 0.1, green: 0.35, blue: 0.9, alpha: 1)
            installColors(theme.ansi(dark: true).enumerated().map { i, c in i == 0 ? SwiftTerm.Color(red8: 80, green8: 80, blue8: 80) : c })
            return
        }
        func fixed(_ c: NSColor) -> NSColor {
            var out = c
            appearance.performAsCurrentDrawingAppearance { out = c.usingColorSpace(.sRGB) ?? c }
            return out
        }
        nativeBackgroundColor = fixed(theme.background)
        nativeForegroundColor = fixed(theme.foreground)
        caretColor = fixed(theme.cursor)
        selectedTextBackgroundColor = fixed(theme.selection)
        installColors(theme.ansi(dark: dark))
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }
}

/// Dono de uma view de terminal que vive tanto quanto a sessão (não quanto a view SwiftUI).
/// Bytes do servidor entram por `feed`; teclado e redimensionamento saem por `onSend`/`onResize`.
@MainActor
public final class TerminalController: NSObject, TerminalViewDelegate {
    public let view: ThemedTerminalView
    public var onSend: ((Data) -> Void)?
    public var onResize: ((Int, Int) -> Void)?
    public var onTitle: ((String) -> Void)?
    public private(set) var cols = 80
    public private(set) var rows = 24

    public var onFocus: (() -> Void)? {
        get { view.onFocus }
        set { view.onFocus = newValue }
    }

    public init(preferences: TerminalPreferences = .init(), useMetal: Bool = true) {
        view = ThemedTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500), font: preferences.font)
        super.init()
        view.terminalDelegate = self
        view.optionAsMetaKey = true
        apply(preferences)
        if useMetal { try? view.setUseMetal(true) } // render na GPU; cai para CoreGraphics se não houver Metal
        // cols/rows chegam por sizeChanged quando a view ganha tamanho.
    }

    /// Aplica tema e fonte (muda na hora em todos os terminais abertos).
    public func apply(_ p: TerminalPreferences) {
        if view.font != p.font { view.font = p.font }
        view.contrast = p.scheme == .contrast
        switch p.scheme {
        case .light: view.appearance = NSAppearance(named: .aqua)
        case .dark, .contrast: view.appearance = NSAppearance(named: .darkAqua)
        case .automatic: view.appearance = nil
        }
        view.applyTheme()
    }

    public func feed(_ data: Data) {
        view.feed(byteArray: ArraySlice([UInt8](data)))
    }

    /// Texto selecionado no terminal (para "Salvar como snippet").
    public func selectedText() -> String? {
        guard let t = view.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// Mensagem local (não vai para o servidor), ex.: "conexão encerrada".
    public func printLocal(_ text: String) {
        view.feed(text: text.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    public func focus() {
        view.window?.makeFirstResponder(view)
        view.onFocus?()
    }

    // MARK: TerminalViewDelegate

    public nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated {
            cols = newCols
            rows = newRows
            onResize?(newCols, newRows)
        }
    }

    public nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        MainActor.assumeIsolated { onSend?(bytes) }
    }

    public nonisolated func setTerminalTitle(source: TerminalView, title: String) {
        MainActor.assumeIsolated { onTitle?(title) }
    }

    public nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public nonisolated func scrolled(source: TerminalView, position: Double) {}
    public nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        MainActor.assumeIsolated { _ = NSWorkspace.shared.open(url) }
    }
    public nonisolated func bell(source: TerminalView) { MainActor.assumeIsolated { NSSound.beep() } }
    public nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
        }
    }
    public nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    public nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// A view do terminal dentro do SwiftUI. Reaproveita a view do controlador (o conteúdo não se perde).
public struct TerminalSurface: NSViewRepresentable {
    let controller: TerminalController

    public init(controller: TerminalController) {
        self.controller = controller
    }

    public func makeNSView(context: Context) -> NSView {
        let container = NSView()
        controller.view.removeFromSuperview()
        controller.view.frame = container.bounds
        controller.view.autoresizingMask = [.width, .height]
        container.addSubview(controller.view)
        DispatchQueue.main.async { controller.focus() }
        return container
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if controller.view.superview !== nsView {
            controller.view.removeFromSuperview()
            controller.view.frame = nsView.bounds
            nsView.addSubview(controller.view)
        }
    }
}
