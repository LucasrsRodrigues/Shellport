import AppKit
import Core
import Storage
import SwiftData
import SwiftUI

/// O que a barra de menus e o atalho global pedem para abrir.
enum WindowRequest {
    case main
    case session(UUID)
}

extension AppSettings {
    /// Ícone na barra de menus (19a). Padrão: ligado.
    static let menuBar = "general.menuBar"
    /// ⌃⌥Espaço abre a busca flutuante (19b). Padrão: ligado.
    static let globalShortcut = "general.globalShortcut"
    /// ⌃⌥1…9 conectam nos favoritos. Padrão: ligado.
    static let favoriteShortcuts = "general.favoriteShortcuts"

    static func flag(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

extension AppServices {
    // MARK: Abrir janelas de qualquer lugar

    /// Abre uma sessão no host em uma janela (ou aba) e traz o app para a frente.
    /// `run`: comando digitado no terminal quando conectar; com `execute` false, fica no prompt sem Enter.
    func openSession(for host: HostRecord, newWindow: Bool = false, run command: String? = nil, execute: Bool = true) {
        let id = connect(host)
        if UserDefaults.standard.bool(forKey: AppSettings.openFilesWithSession) { layout(for: id).showingFiles = true }
        if let command, let session = sessions.session(id) { send(command, to: session, execute: execute) }
        let wasAutomatic = NSWindow.allowsAutomaticWindowTabbing
        if newWindow || UserDefaults.standard.string(forKey: AppSettings.connectIn) == "window" {
            NSWindow.allowsAutomaticWindowTabbing = false
        }
        NSApp.activate()
        windowOpener?(.session(id))
        DispatchQueue.main.async { NSWindow.allowsAutomaticWindowTabbing = wasAutomatic }
    }

    /// Janela de uma sessão já aberta (a da raiz do layout).
    func showSession(_ rootID: UUID) {
        NSApp.activate()
        windowOpener?(.session(rootID))
    }

    /// Traz a janela de hosts; abre uma nova só se não houver.
    func showMainWindow() {
        NSApp.activate()
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            windowOpener?(.main)
        }
    }

    /// Espera a sessão conectar e digita o comando.
    private func send(_ command: String, to session: Session, execute: Bool) {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                switch session.state {
                case .connected:
                    try? await Task.sleep(for: .milliseconds(400)) // o prompt aparece depois do login
                    session.send(Data((command + (execute ? "\n" : "")).utf8))
                    return
                case .failed, .closed:
                    return
                default:
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    // MARK: Dados para a barra de menus e a busca

    var allHosts: [HostRecord] { (try? container.mainContext.fetch(FetchDescriptor<HostRecord>(sortBy: [SortDescriptor(\.alias)]))) ?? [] }
    var allTunnels: [TunnelRecord] { (try? container.mainContext.fetch(FetchDescriptor<TunnelRecord>(sortBy: [SortDescriptor(\.name)]))) ?? [] }
    var allSnippets: [SnippetRecord] { (try? container.mainContext.fetch(FetchDescriptor<SnippetRecord>())) ?? [] }

    /// Janelas de sessão abertas (uma por raiz de layout), com o host.
    var openSessionWindows: [(rootID: UUID, session: Session)] {
        sessions.sessions.values
            .filter { hasLayout($0.id) }
            .sorted { $0.title < $1.title }
            .map { ($0.id, $0) }
    }

    func toggleTunnel(_ t: TunnelRecord) {
        if tunnels.state(t.id).isOn { tunnels.stop(t.id) } else { startTunnel(TunnelDefinition(t)) }
    }

    func runSnippet(_ snippetID: UUID, on hostID: UUID) {
        guard let s = allSnippets.first(where: { $0.id == snippetID }), let h = allHosts.first(where: { $0.id == hostID }) else { return }
        let text = SnippetTemplate.render(s.command, values: s.defaults).text
        s.lastUsedAt = Date()
        try? container.mainContext.save()
        openSession(for: h, run: text, execute: Launcher.runsImmediately(s, on: h))
    }

    // MARK: Atalhos globais

    static let launcherHotKey: UInt32 = 100

    /// (Re)registra ⌃⌥Espaço e ⌃⌥1…9 conforme os Ajustes. Seguro chamar várias vezes.
    func applyGlobalShortcuts() {
        let keys = GlobalHotKeys.shared
        if AppSettings.flag(AppSettings.globalShortcut) {
            keys.register(Self.launcherHotKey, .launcher) { [weak self] in
                guard let self else { return }
                LauncherPanelController.shared.toggle(services: self)
            }
        } else {
            keys.unregister(Self.launcherHotKey)
        }
        keys.unregister { $0 >= 1 && $0 <= 9 }
        if AppSettings.flag(AppSettings.favoriteShortcuts) {
            for n in 1...9 {
                keys.register(UInt32(n), .favorite(n)) { [weak self] in
                    guard let self, !self.lock.isLocked else { return }
                    let favs = Launcher.favorites(self.allHosts)
                    if n <= favs.count { self.openSession(for: favs[n - 1]) }
                }
            }
        }
    }
}
