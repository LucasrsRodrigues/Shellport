import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI
import TerminalKit

/// Cena principal. O alvo do app (App/) só faz `MainScene()` no @main.
public struct MainScene: Scene {
    let container: ModelContainer
    @State private var services: AppServices
    @AppStorage(AppSettings.menuBar) private var showMenuBar = true

    @MainActor
    public init() {
        Self.migrateSettings()
        do {
            let c = try LibraryStore.makeContainer()
            container = c
            _services = State(initialValue: AppServices(container: c))
        } catch {
            fatalError("Não foi possível abrir a biblioteca de hosts: \(error)")
        }
    }

    /// O app se chamava "SSH Client" (bundle app.sshclient.dev): traz os Ajustes antigos uma vez.
    private static func migrateSettings() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "migratedFromSSHClient") else { return }
        if let old = d.persistentDomain(forName: "app.sshclient.dev") {
            for (k, v) in old where d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "migratedFromSSHClient")
    }

    public var body: some Scene {
        WindowGroup("Shellport", id: "main") {
            RootView()
                .frame(minWidth: 860, minHeight: 520)
                .background(WindowAccessor { window in
                    // Hosts e sessões no mesmo grupo de abas nativas (Figma 04).
                    window.tabbingMode = .preferred
                    window.tabbingIdentifier = WindowAccessor.tabGroup
                })
                .lockOverlay()
                .environment(services)
        }
        .modelContainer(container)
        .windowToolbarStyle(.unified)

        // Uma janela (aba) por sessão SSH.
        WindowGroup("Sessão", id: "session", for: UUID.self) { $sessionID in
            SessionWindow(sessionID: sessionID)
                .lockOverlay()
                .environment(services)
        }
        .modelContainer(container)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 980, height: 620)

        // Barra de menus (Figma 19a): conectar sem abrir a janela principal.
        // A ligação só grava quando o valor muda: ligado direto ao @AppStorage, o MenuBarExtra
        // regravava o valor a cada atualização e a cena ficava se atualizando sem parar (100% de CPU).
        MenuBarExtra(isInserted: Binding(get: { showMenuBar }, set: { if $0 != showMenuBar { showMenuBar = $0 } })) {
            MenuBarContent()
                .environment(services)
                .modelContainer(container)
        } label: {
            MenuBarLabel().environment(services)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .lockOverlay()
                .environment(services)
                .modelContainer(container)
        }
        .commands {
            HostCommands()
            TerminalCommands(services: services)
        }
    }
}

/// Estado da janela: filtro da barra lateral, busca, seleção e painéis.
@MainActor
@Observable
final class LibraryModel {
    var filter: LibraryFilter? = .all
    var search = ""
    var selection: Set<UUID> = []
    var showingImport = false
    var showingInspector = false
    var showingQuickSearch = false
    /// Host recém-criado: o inspector abre com o cursor no nome.
    var focusNewAlias = false
    /// Hosts esperando confirmação para apagar.
    var pendingDelete: Set<UUID> = []
}

/// Ações da biblioteca, usadas pela tela, pelo ⌘K e pelo menu Host.
@MainActor
struct LibraryActions {
    let newHost: () -> Void
    let connect: (HostRecord) -> Void
}

struct RootView: View {
    @State private var model = LibraryModel()
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @Environment(\.openWindow) private var openWindow
    @Query private var hosts: [HostRecord]

    init(initialSelection: UUID? = nil, showInspector: Bool = false, showQuickSearch: Bool = false, filter: LibraryFilter = .all) {
        let m = LibraryModel()
        m.filter = filter
        if let initialSelection { m.selection = [initialSelection] }
        m.showingInspector = showInspector
        m.showingQuickSearch = showQuickSearch
        _model = State(initialValue: m)
    }

    private var actions: LibraryActions {
        LibraryActions(newHost: newHost, connect: connect)
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            HostsScreen(model: model, actions: actions)
        }
        .environment(model)
        .overlay {
            if model.showingQuickSearch {
                ZStack(alignment: .top) {
                    Rectangle().fill(DS.Background.overlay).ignoresSafeArea()
                        .onTapGesture { model.showingQuickSearch = false }
                    QuickSearchPalette(
                        onConnect: { h in model.showingQuickSearch = false; connect(h) },
                        onNewHost: { model.showingQuickSearch = false; newHost() },
                        onImport: { model.showingQuickSearch = false; model.showingImport = true },
                        onClose: { model.showingQuickSearch = false })
                    .padding(.top, 90)
                }
            }
        }
        .sheet(isPresented: $model.showingImport) {
            ImportSheet()
        }
        .onAppear {
            // Também registra aqui: com o ícone da barra de menus desligado, é a janela principal que abre as outras.
            if services.windowOpener == nil {
                services.registerWindowOpener { req in
                    switch req {
                    case .main: openWindow(id: "main")
                    case .session(let id): openWindow(id: "session", value: id)
                    }
                }
            }
            services.applyGlobalShortcuts()
            if services.pendingNewHost { services.pendingNewHost = false; newHost() }
        }
        .onChange(of: services.pendingNewHost) { _, now in
            if now { services.pendingNewHost = false; newHost() }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !model.pendingDelete.isEmpty }, set: { if !$0 { model.pendingDelete = [] } })) {
            Button("Apagar", role: .destructive, action: deletePending)
        } message: {
            Text("A senha salva no Keychain também é apagada. O ~/.ssh/config e as chaves não são alterados.")
        }
        .focusedSceneValue(\.libraryCommands, LibraryCommands(
            newHost: newHost,
            quickSearch: { model.showingQuickSearch.toggle() },
            connectSelection: selectedHosts.isEmpty ? nil : { selectedHosts.forEach(connect) },
            toggleInspector: { model.showingInspector.toggle() },
            deleteSelection: model.selection.isEmpty ? nil : { model.pendingDelete = model.selection },
            toggleFavorite: selectedHosts.isEmpty ? nil : { selectedHosts.forEach { $0.isFavorite.toggle() } }
        ))
    }

    private var selectedHosts: [HostRecord] { hosts.filter { model.selection.contains($0.id) } }

    private var deleteTitle: String {
        let names = hosts.filter { model.pendingDelete.contains($0.id) }.map(\.alias)
        return names.count == 1 ? "Apagar \(names[0])?" : "Apagar \(names.count) hosts?"
    }

    private func newHost() {
        let taken = Set(hosts.map(\.alias))
        let host = HostRecord(alias: HostValidation.freshAlias(taken: taken), hostname: "", user: NSUserName())
        if case .group(let gid) = model.filter ?? .all {
            host.group = try? context.fetch(FetchDescriptor<GroupRecord>(predicate: #Predicate { $0.id == gid })).first
            host.colorName = host.group?.colorName ?? host.colorName
        }
        context.insert(host)
        try? context.save()
        model.search = ""
        model.selection = [host.id]
        model.focusNewAlias = true
        model.showingInspector = true
    }

    private func connect(_ host: HostRecord) {
        let id = services.connect(host)
        if UserDefaults.standard.bool(forKey: AppSettings.openFilesWithSession) {
            services.layout(for: id).showingFiles = true
        }
        // "Nova janela" nos Ajustes: abre sem juntar às abas.
        let wasAutomatic = NSWindow.allowsAutomaticWindowTabbing
        if UserDefaults.standard.string(forKey: AppSettings.connectIn) == "window" { NSWindow.allowsAutomaticWindowTabbing = false }
        openWindow(id: "session", value: id)
        DispatchQueue.main.async { NSWindow.allowsAutomaticWindowTabbing = wasAutomatic }
    }

    private func deletePending() {
        for h in hosts where model.pendingDelete.contains(h.id) {
            if let ref = h.secretRef { try? KeychainVault().delete(ref: ref) }
            context.delete(h)
        }
        try? context.save()
        model.selection.subtract(model.pendingDelete)
        model.pendingDelete = []
    }
}

// MARK: - Menu "Host" e atalhos

struct LibraryCommands {
    let newHost: () -> Void
    let quickSearch: () -> Void
    let connectSelection: (() -> Void)?
    let toggleInspector: () -> Void
    let deleteSelection: (() -> Void)?
    let toggleFavorite: (() -> Void)?
}

struct SessionCommands {
    let newSessionSameHost: () -> Void
    let splitSideBySide: (() -> Void)?
    let splitStacked: (() -> Void)?
    let closePane: (() -> Void)?
    let toggleFiles: () -> Void
    let toggleSnippets: () -> Void
    let saveSelectionAsSnippet: (() -> Void)?
}

extension FocusedValues {
    @Entry var libraryCommands: LibraryCommands?
    @Entry var sessionCommands: SessionCommands?
}

struct HostCommands: Commands {
    @FocusedValue(\.libraryCommands) private var library
    @FocusedValue(\.sessionCommands) private var session

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Novo host") { library?.newHost() }
                .keyboardShortcut("n")
                .disabled(library == nil)
            Button("Nova sessão no host atual") { session?.newSessionSameHost() }
                .keyboardShortcut("t")
                .disabled(session == nil)
        }
        CommandMenu("Sessão") {
            Button("Dividir lado a lado") { session?.splitSideBySide?() }
                .keyboardShortcut("d")
                .disabled(session?.splitSideBySide == nil)
            Button("Dividir empilhado") { session?.splitStacked?() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(session?.splitStacked == nil)
            Button("Fechar painel") { session?.closePane?() }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(session?.closePane == nil)
            Divider()
            Button("Arquivos (SFTP)") { session?.toggleFiles() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(session == nil)
            Divider()
            // ⌃S fica com o terminal (busca do Emacs/bash, XOFF); por isso ⇧⌘S.
            Button("Snippets…") { session?.toggleSnippets() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(session == nil)
            Button("Salvar seleção como snippet…") { session?.saveSelectionAsSnippet?() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(session?.saveSelectionAsSnippet == nil)
        }
        CommandMenu("Host") {
            Button("Busca rápida…") { library?.quickSearch() }
                .keyboardShortcut("k")
                .disabled(library == nil)
            Button("Conectar") { library?.connectSelection?() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(library?.connectSelection == nil)
            Divider()
            Button("Mostrar editor") { library?.toggleInspector() }
                .keyboardShortcut("i")
                .disabled(library == nil)
            Button("Favoritar") { library?.toggleFavorite?() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(library?.toggleFavorite == nil)
            Divider()
            Button("Apagar…") { library?.deleteSelection?() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(library?.deleteSelection == nil)
        }
    }
}

/// Menu Visualizar: fonte e tema do terminal (valem para todas as sessões).
struct TerminalCommands: Commands {
    let services: AppServices

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button("Bloquear agora") { services.lock.lock() }
                .keyboardShortcut("l", modifiers: [.command, .control])
            Button("Verificar status dos hosts") { services.checkStatusNow() }
                .keyboardShortcut("r", modifiers: [.command, .option])
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Aumentar fonte do terminal") { services.adjustFont(1) }
                .keyboardShortcut("+")
            Button("Diminuir fonte do terminal") { services.adjustFont(-1) }
                .keyboardShortcut("-")
            Button("Fonte do terminal no tamanho padrão") { services.terminalPreferences.fontSize = 13 }
                .keyboardShortcut("0")
            Picker("Tema do terminal", selection: Binding(
                get: { services.terminalPreferences.scheme },
                set: { services.terminalPreferences.scheme = $0 }
            )) {
                ForEach(TerminalPreferences.Scheme.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Divider()
        }
    }
}
