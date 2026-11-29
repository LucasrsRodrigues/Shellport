import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI
import TerminalKit

/// Ajustes (Figma 08a–d): Geral, Terminal, Segurança e Atalhos. Abre com ⌘,.
public struct SettingsView: View {
    @Environment(AppServices.self) private var services

    public init() {}

    public var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Geral", systemImage: "slider.horizontal.3") }
            TerminalSettings().tabItem { Label("Terminal", systemImage: "terminal") }
            SecuritySettings().tabItem { Label("Segurança", systemImage: "lock") }
            ShortcutsSettings().tabItem { Label("Atalhos", systemImage: "keyboard") }
        }
        .frame(width: 640)
    }
}

/// Abas soltas, para os snapshots.
enum SettingsTabs {
    @MainActor static var general: some View { GeneralSettings() }
    @MainActor static var terminal: some View { TerminalSettings() }
    @MainActor static var security: some View { SecuritySettings() }
    @MainActor static var shortcuts: some View { ShortcutsSettings() }
}

// MARK: - 08c Geral

private struct GeneralSettings: View {
    @Environment(AppServices.self) private var services
    @AppStorage(AppSettings.statusInterval) private var statusInterval = 300
    @AppStorage(AppSettings.connectIn) private var connectIn = "tab"
    @AppStorage(AppSettings.openFilesWithSession) private var openFiles = false
    @AppStorage("hostsViewMode") private var viewMode = "grid"
    @AppStorage(AppSettings.menuBar) private var menuBar = true
    @AppStorage(AppSettings.globalShortcut) private var globalShortcut = true
    @AppStorage(AppSettings.favoriteShortcuts) private var favoriteShortcuts = true

    var body: some View {
        Form {
            Picker("Ao conectar:", selection: $connectIn) {
                Text("Abrir em nova aba").tag("tab")
                Text("Abrir em nova janela").tag("window")
            }
            Toggle("Abrir o painel SFTP junto com o terminal", isOn: $openFiles)
            Picker("Hosts em:", selection: $viewMode) {
                Text("Grade").tag("grid")
                Text("Lista").tag("list")
            }
            .pickerStyle(.segmented)
            Section("Barra de menus e atalhos") {
                Toggle("Mostrar ícone na barra de menus", isOn: $menuBar)
                Toggle("⌃⌥Espaço abre a busca de qualquer app", isOn: $globalShortcut)
                    .onChange(of: globalShortcut) { services.applyGlobalShortcuts() }
                Toggle("⌃⌥1…9 conectam nos favoritos", isOn: $favoriteShortcuts)
                    .onChange(of: favoriteShortcuts) { services.applyGlobalShortcuts() }
                if globalShortcut && GlobalHotKeys.shared.conflicts.contains(.launcher) {
                    Label("Outro app já usa ⌃⌥Espaço; o atalho não foi registrado.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DS.Status.warning)
                }
                Text("Os favoritos seguem a ordem alfabética: o primeiro é ⌃⌥1. Fechar todas as janelas não fecha o app; use Sair na barra de menus.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
            Section("Status dos hosts") {
                Picker("Verificar:", selection: $statusInterval) {
                    Text("Nunca").tag(0)
                    Text("A cada minuto").tag(60)
                    Text("A cada 5 minutos").tag(300)
                    Text("A cada 15 minutos").tag(900)
                }
                .onChange(of: statusInterval) { services.applyStatusInterval() }
                Button("Verificar agora") { services.checkStatusNow() }
                Text("Abre uma conexão TCP, lê a identificação do servidor SSH e fecha, sem fazer login. Cada verificação aparece no log do sshd; em servidores com fail2ban agressivo, desligue no editor do host.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, DS.Space.m)
    }
}

// MARK: - 08a Terminal

private struct TerminalSettings: View {
    @Environment(AppServices.self) private var services
    private let fonts: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return names.filter { NSFont(name: $0, size: 13)?.isFixedPitch == true && !$0.contains("Bold") && !$0.contains("Italic") }.sorted()
    }()

    var body: some View {
        @Bindable var services = services
        Form {
            Section("Tema") {
                HStack(spacing: DS.Space.l) {
                    ForEach(TerminalPreferences.Scheme.allCases, id: \.self) { scheme in
                        ThemeCard(scheme: scheme, selected: services.terminalPreferences.scheme == scheme)
                            .onTapGesture { services.terminalPreferences.scheme = scheme }
                    }
                }
                Text("Automático acompanha o modo claro/escuro do Mac.").font(.callout).foregroundStyle(DS.Label.secondary)
            }
            Section("Fonte") {
                Picker("Fonte:", selection: $services.terminalPreferences.fontName) {
                    Text("JetBrains Mono (Nerd Font, se instalada)").tag("")
                    Divider()
                    ForEach(fonts, id: \.self) { Text(NSFont(name: $0, size: 13)?.displayName ?? $0).tag($0) }
                }
                Stepper(value: $services.terminalPreferences.fontSize, in: TerminalPreferences.fontSizes, step: 1) {
                    LabeledContent("Tamanho:", value: "\(Int(services.terminalPreferences.fontSize)) pt")
                }
                Text("Nerd Fonts mostram os ícones de prompts como Starship e Powerlevel10k. ⌘+ e ⌘− também mudam o tamanho.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
            Section("Renderização") {
                LabeledContent("GPU:", value: "Metal (automático)")
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, DS.Space.m)
    }
}

/// Prévia do tema (cartões do Figma 08a).
private struct ThemeCard: View {
    let scheme: TerminalPreferences.Scheme
    let selected: Bool
    @Environment(\.colorScheme) private var system

    private var colors: (bg: Color, fg: Color, accent: Color) {
        let dark = scheme == .dark || (scheme == .automatic && system == .dark)
        switch scheme {
        case .contrast: return (.black, .white, Color(red: 0, green: 1, blue: 0.42))
        default: return dark ? (Color(red: 0.08, green: 0.08, blue: 0.09), Color(white: 0.9), Color(red: 0.35, green: 0.82, blue: 0.44))
                             : (Color(white: 0.99), Color(white: 0.12), Color(red: 0.12, green: 0.62, blue: 0.23))
        }
    }

    var body: some View {
        VStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text("$ ls -la").foregroundStyle(colors.accent)
                Text("README.md").foregroundStyle(colors.fg)
                Text("src/  tests/").foregroundStyle(colors.fg.opacity(0.7))
            }
            .font(DS.Mono.small)
            .padding(DS.Space.m)
            .frame(width: 112, height: 70, alignment: .topLeading)
            .background(colors.bg, in: RoundedRectangle(cornerRadius: DS.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md).strokeBorder(selected ? AnyShapeStyle(DS.accent) : AnyShapeStyle(DS.separator), lineWidth: selected ? 3 : 1))
            Text(scheme.label).font(.callout).foregroundStyle(selected ? DS.Label.primary : DS.Label.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 08b Segurança

private struct SecuritySettings: View {
    @Environment(AppServices.self) private var services
    @Environment(\.modelContext) private var context
    @AppStorage(AppSettings.touchIDOncePerSession) private var oncePerSession = false
    @AppStorage(AppSettings.lockAfterMinutes) private var lockAfter = 15
    @AppStorage(AppSettings.lockWithScreen) private var lockWithScreen = true
    @State private var exportMessage: String?
    @State private var showingImport = false

    var body: some View {
        Form {
            Section("Touch ID") {
                Picker("Pedir Touch ID:", selection: $oncePerSession) {
                    Text("A cada conexão").tag(false)
                    Text("Uma vez por sessão do app").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: oncePerSession) { _, v in services.vault.oncePerAppSession = v }
                Text("Vale para senhas, passphrases e chaves guardadas no Keychain. Bloquear o app esquece a autorização.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
            Section("Bloqueio") {
                Picker("Bloquear após:", selection: $lockAfter) {
                    Text("Nunca").tag(0)
                    Text("5 minutos sem uso").tag(5)
                    Text("15 minutos sem uso").tag(15)
                    Text("30 minutos sem uso").tag(30)
                    Text("1 hora sem uso").tag(60)
                }
                Toggle("Bloquear quando a tela do Mac bloquear", isOn: $lockWithScreen)
                Button("Bloquear agora") { services.lock.lock() }
            }
            Section("Chaves de servidor") {
                LabeledContent("Arquivo:") {
                    HStack {
                        Text("~/.ssh/known_hosts").font(DS.Mono.small)
                        Button("Mostrar no Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/known_hosts")])
                        }
                    }
                }
                Text("Mesmo arquivo do OpenSSH. Host novo pede confirmação; chave alterada bloqueia a conexão.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
            Section("~/.ssh/config") {
                HStack {
                    Button("Importar ~/.ssh/config…") { showingImport = true }
                    Button("Exportar…", action: export)
                }
                Text(exportMessage ?? "A exportação gera um arquivo à parte; inclua no seu config com: Include ~/.ssh/config-sshclient. O ~/.ssh/config nunca é alterado pelo app.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, DS.Space.m)
        .sheet(isPresented: $showingImport) { ImportSheet() }
    }

    private func export() {
        let hosts = (try? context.fetch(FetchDescriptor<HostRecord>())) ?? []
        let keys = (try? context.fetch(FetchDescriptor<KeyRecord>())) ?? []
        let panel = NSSavePanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.nameFieldStringValue = "config-sshclient"
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(ConfigExporter.render(hosts, keys: keys).utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            exportMessage = "\(hosts.count) hosts exportados para \((url.path as NSString).abbreviatingWithTildeInPath)."
        } catch {
            exportMessage = "Não foi possível exportar: \(error.localizedDescription)"
        }
    }
}

// MARK: - 08d Atalhos

private struct ShortcutsSettings: View {
    private let rows: [(String, String, String)] = [
        ("Hosts", "Busca rápida", "⌘K"), ("Hosts", "Novo host", "⌘N"), ("Hosts", "Conectar seleção", "⌘↩"),
        ("Hosts", "Mostrar editor", "⌘I"), ("Hosts", "Favoritar", "⌥⌘F"), ("Hosts", "Apagar", "⌘⌫"),
        ("Sessão", "Nova sessão no host atual", "⌘T"), ("Sessão", "Dividir lado a lado", "⌘D"),
        ("Sessão", "Dividir empilhado", "⇧⌘D"), ("Sessão", "Fechar painel", "⌥⌘W"), ("Sessão", "Arquivos (SFTP)", "⇧⌘F"), ("Sessão", "Snippets", "⇧⌘S"), ("Sessão", "Salvar seleção como snippet", "⌥⌘S"),
        ("App", "Verificar status dos hosts", "⌥⌘R"),
        ("De qualquer app", "Busca flutuante", "⌃⌥Espaço"), ("De qualquer app", "Conectar no favorito 1…9", "⌃⌥1…9"),
        ("Terminal", "Aumentar / diminuir fonte", "⌘+ / ⌘−"), ("App", "Bloquear agora", "⌃⌘L"), ("App", "Ajustes", "⌘,"),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(rows, id: \.1) { group, action, keys in
                    LabeledContent {
                        KeyCap(keys)
                    } label: {
                        HStack(spacing: DS.Space.l) {
                            Text(group).font(.callout).foregroundStyle(DS.Label.tertiary).frame(width: 64, alignment: .leading)
                            Text(action)
                        }
                    }
                }
            } footer: {
                Text("Personalizar atalhos e o atalho global chegam na v1/v2.").font(.callout).foregroundStyle(DS.Label.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, DS.Space.m)
    }
}
