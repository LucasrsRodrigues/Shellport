import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI
import TerminalKit

/// Serviços do app compartilhados pelas janelas: sessões, terminais e prompts.
@MainActor
@Observable
public final class AppServices: CredentialPrompter {
    public let sessions: SessionManager
    @ObservationIgnored let container: ModelContainer
    @ObservationIgnored private var terminals: [UUID: TerminalController] = [:]
    /// Painéis de cada janela de sessão (chave: sessão que abriu a janela).
    @ObservationIgnored private var layouts: [UUID: PaneLayout] = [:]
    /// Tema e fonte do terminal; mudar aplica em todos os terminais abertos.
    public var terminalPreferences = TerminalPreferences.load() {
        didSet {
            terminalPreferences.save()
            for t in terminals.values { t.apply(terminalPreferences) }
        }
    }
    /// Desligado só nos snapshots (o Metal não aparece em captura fora da tela).
    @ObservationIgnored public var terminalUsesMetal = true

    /// Cofre usado pelas sessões e pela tela de chaves (Touch ID a cada uso ou uma vez por sessão do app).
    public let vault: SessionPresenceVault
    public let lock = AppLock()
    /// Status online/offline e latência (v1). Intervalo em Ajustes → Geral.
    public let monitor: HostMonitor
    /// Túneis ligados (onda 8). Cada um com a própria conexão.
    public let tunnels: TunnelManager
    /// Quem sabe abrir janelas (registrado por views com `openWindow`): barra de menus e atalho global.
    @ObservationIgnored private(set) var windowOpener: ((WindowRequest) -> Void)?
    /// "Novo host…" pedido pela barra de menus: a janela de hosts consome.
    var pendingNewHost = false

    func registerWindowOpener(_ opener: @escaping (WindowRequest) -> Void) {
        windowOpener = opener
    }

    public init(container: ModelContainer, sessions: SessionManager? = nil, monitor: HostMonitor = HostMonitor()) {
        self.monitor = monitor
        let vault = SessionPresenceVault(oncePerAppSession: UserDefaults.standard.bool(forKey: AppSettings.touchIDOncePerSession))
        self.vault = vault
        self.container = container
        let manager = sessions ?? SessionManager(vault: vault)
        self.sessions = manager
        self.tunnels = TunnelManager(manager: manager)
        self.sessions.prompter = self
        lock.onLock = { [weak vault] in vault?.forget() }
        lock.start()
        applyStatusInterval()
        monitor.start(targets: { [weak self] in self?.statusTargets() ?? [] },
                      isActive: { [weak self] in NSApp.isActive && !(self?.lock.isLocked ?? true) })
        self.sessions.onConnected = { [weak self] hostID in
            self?.touch(hostID)
            self?.sessionCountChanged(hostID)
        }
        self.sessions.onSecretSaved = { [weak self] hostID, ref in self?.saveSecretRef(ref, for: hostID) }
    }

    // MARK: Conectar

    /// Abre uma sessão para o host e devolve o id para abrir a janela/aba.
    func connect(_ host: HostRecord) -> UUID {
        let library = (try? container.mainContext.fetch(FetchDescriptor<HostRecord>())) ?? []
        let keys = (try? container.mainContext.fetch(FetchDescriptor<KeyRecord>())) ?? []
        let spec = HostSpec.make(for: host, library: library, config: ConfigImporter.defaultConfig(), keys: keys)
        return sessions.open(spec).id
    }

    /// Mais uma sessão com a mesma configuração (⌘T).
    func reopen(_ spec: HostSpec) -> UUID {
        sessions.open(spec).id
    }

    /// Status do host para o card: sessão aberta manda; senão, a última sonda.
    func status(for hostID: UUID) -> HostStatus {
        let states = sessions.sessions.values.filter { $0.spec.hostID == hostID }.map(\.state)
        if states.contains(.connected) { return .online }
        if states.contains(.connecting) { return .connecting }
        switch monitor.statuses[hostID]?.result {
        case .online: return .online
        case .notSSH: return .connecting // porta aberta, mas não respondeu como SSH: atenção
        case .offline: return .offline
        case nil: return .unknown
        }
    }

    /// "24 ms" (da última sonda), para cards e lista.
    func latency(for hostID: UUID) -> String? {
        monitor.statuses[hostID]?.result.latencyMilliseconds.map { "\($0) ms" }
    }

    /// Texto do status para o editor: "Online · 24 ms · verificado há 1 min".
    func statusDetail(for hostID: UUID) -> String? {
        guard let s = monitor.statuses[hostID] else { return nil }
        let when = CardMapper.relative.localizedString(for: s.checkedAt, relativeTo: Date())
        let via = s.via.map { " (via \($0))" } ?? ""
        switch s.result {
        case .online(_, let banner):
            return "Online\(via) · \(s.result.latencyMilliseconds ?? 0) ms · \(banner.replacingOccurrences(of: "SSH-2.0-", with: "")) · verificado \(when)"
        case .notSSH:
            return "Porta aberta, mas não respondeu como SSH\(via) · verificado \(when)"
        case .offline(let reason):
            return "Offline\(via): \(reason) · verificado \(when)"
        }
    }

    func statusTargets() -> [HostMonitor.Target] {
        let hosts = (try? container.mainContext.fetch(FetchDescriptor<HostRecord>())) ?? []
        return HostMonitor.targets(for: hosts, config: ConfigImporter.defaultConfig())
    }

    public func statusTargetsForSnapshots() -> [HostMonitor.Target] { statusTargets() }

    func checkStatusNow() {
        Task { await monitor.refresh(statusTargets()) }
    }

    /// Lê o intervalo dos Ajustes (segundos; 0 = desligado).
    func applyStatusInterval() {
        let secs = UserDefaults.standard.object(forKey: AppSettings.statusInterval) as? Int ?? 300
        monitor.interval = secs > 0 ? .seconds(secs) : nil
    }

    /// Terminal da sessão: criado uma vez e ligado aos bytes da sessão.
    func terminal(for session: Session) -> TerminalController {
        if let t = terminals[session.id] { return t }
        let t = TerminalController(preferences: terminalPreferences, useMetal: terminalUsesMetal)
        t.onSend = { [weak session] data in session?.send(data) }
        t.onResize = { [weak session] cols, rows in session?.resize(cols: cols, rows: rows) }
        t.onTitle = { [weak session] title in session?.setRemoteTitle(title) }
        terminals[session.id] = t
        Task { [weak t] in
            for await chunk in session.output { t?.feed(chunk) }
        }
        return t
    }

    func closeSession(_ id: UUID) {
        let hostID = sessions.session(id)?.spec.hostID
        sessions.session(id)?.close()
        terminals[id] = nil
        if let hostID { sessionCountChanged(hostID, excluding: id) }
    }

    // MARK: Túneis

    func tunnelDefinitions() -> [TunnelDefinition] {
        ((try? container.mainContext.fetch(FetchDescriptor<TunnelRecord>())) ?? []).map(TunnelDefinition.init)
    }

    func spec(forHost id: UUID) -> HostSpec? {
        guard let h = host(id) else { return nil }
        let ctx = container.mainContext
        return HostSpec.make(for: h, library: (try? ctx.fetch(FetchDescriptor<HostRecord>())) ?? [],
                             config: ConfigImporter.defaultConfig(), keys: (try? ctx.fetch(FetchDescriptor<KeyRecord>())) ?? [])
    }

    func startTunnel(_ def: TunnelDefinition) {
        guard let spec = spec(forHost: def.hostID) else { return }
        tunnels.start(def, spec: spec)
    }

    /// Sessões conectadas no host mudaram: liga ou desliga os túneis "abrir ao conectar".
    private func sessionCountChanged(_ hostID: UUID, excluding closed: UUID? = nil) {
        let open = sessions.sessions.values.filter { s in
            guard s.spec.hostID == hostID, s.id != closed else { return false }
            if case .connected = s.state { return true }
            return false
        }
        let spec = open.first?.spec
        tunnels.sessionsChanged(hostID: hostID, openCount: open.count, definitions: tunnelDefinitions()) { spec }
    }

    // MARK: Snippets

    /// Execuções em andamento ou recentes (uma folha por execução).
    var batchRuns: [BatchRun] = []

    /// Monta e inicia a execução de um snippet em vários hosts (tela 13).
    func run(_ snippet: SnippetRecord, on hosts: [HostRecord], command: String, mode: BatchRun.Mode) -> BatchRun {
        let ctx = container.mainContext
        let library = (try? ctx.fetch(FetchDescriptor<HostRecord>())) ?? []
        let keys = (try? ctx.fetch(FetchDescriptor<KeyRecord>())) ?? []
        let config = ConfigImporter.defaultConfig()
        let specs = hosts.map { HostSpec.make(for: $0, library: library, config: config, keys: keys) }
        let run = BatchRun(title: snippet.name, command: command, specs: specs, mode: mode, manager: sessions)
        snippet.lastUsedAt = Date()
        try? ctx.save()
        batchRuns.append(run)
        run.start()
        return run
    }

    // MARK: Chaves

    /// Instala a chave pública no authorized_keys do host (tela 16b), pelo acesso que o host já tem.
    func installKey(_ key: KeyRecord, on host: HostRecord) -> BatchRun {
        let ctx = container.mainContext
        let spec = HostSpec.make(for: host, library: (try? ctx.fetch(FetchDescriptor<HostRecord>())) ?? [],
                                 config: ConfigImporter.defaultConfig(), keys: (try? ctx.fetch(FetchDescriptor<KeyRecord>())) ?? [])
        let run = BatchRun(title: "Instalar \(key.name)", command: KeyInstaller.command(publicKey: key.publicKey),
                           specs: [spec], mode: .parallel, manager: sessions)
        run.timeout = .seconds(30)
        run.start()
        return run
    }

    // MARK: Painéis

    func hasLayout(_ rootID: UUID) -> Bool { layouts[rootID] != nil }

    func layout(for rootID: UUID) -> PaneLayout {
        if let l = layouts[rootID] { return l }
        let l = PaneLayout(root: rootID)
        layouts[rootID] = l
        return l
    }

    /// Divide o painel ativo: nova sessão no mesmo host, lado a lado ou empilhada.
    func split(_ layout: PaneLayout, axis: PaneLayout.Axis) {
        guard layout.panes.count < PaneLayout.maxPanes, let active = sessions.session(layout.active) else { return }
        if layout.panes.count == 1 { layout.axis = axis }
        let new = sessions.open(active.spec)
        layout.insert(new.id, after: layout.active)
    }

    func closePane(_ layout: PaneLayout, _ id: UUID) {
        guard layout.panes.count > 1 else { return }
        closeSession(id)
        layout.remove(id)
    }

    /// Fecha a janela inteira: todas as sessões dos painéis.
    func closeWindow(_ rootID: UUID) {
        let ids = layouts[rootID]?.panes ?? [rootID]
        for id in ids { closeSession(id) }
        layouts[rootID] = nil
    }

    // MARK: Fonte

    func adjustFont(_ delta: CGFloat) {
        let r = TerminalPreferences.fontSizes
        terminalPreferences.fontSize = min(max(terminalPreferences.fontSize + delta, r.lowerBound), r.upperBound)
    }

    // MARK: Banco

    private func host(_ id: UUID) -> HostRecord? {
        try? container.mainContext.fetch(FetchDescriptor<HostRecord>(predicate: #Predicate { $0.id == id })).first
    }

    private func touch(_ hostID: UUID) {
        host(hostID)?.lastConnectedAt = Date()
        try? container.mainContext.save()
    }

    private func saveSecretRef(_ ref: String, for hostID: UUID) {
        guard let h = host(hostID) else { return }
        if let old = h.secretRef, old != ref { try? KeychainVault().delete(ref: old) }
        h.secretRef = ref
        try? container.mainContext.save()
    }

    // MARK: CredentialPrompter

    public func passphrase(forKeyAt path: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = "Passphrase de \((path as NSString).lastPathComponent)"
        alert.informativeText = "A chave \((path as NSString).abbreviatingWithTildeInPath) é protegida por passphrase. Ela fica só na memória durante a conexão."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Desbloquear")
        alert.addButton(withTitle: "Cancelar")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn && !field.stringValue.isEmpty ? field.stringValue : nil
    }
}
