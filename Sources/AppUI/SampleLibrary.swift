import AppKit
import Storage
import SwiftData
import SwiftUI
import DesignSystem
import Core

/// Dados de exemplo iguais aos da tela 01 do Figma (previews e snapshots).
public enum SampleLibrary {
    @MainActor
    public static func seed(_ context: ModelContext, now: Date = Date()) {
        let prod = GroupRecord(name: "Produção", sortIndex: 0, colorName: "pink")
        let staging = GroupRecord(name: "Staging", sortIndex: 1, colorName: "orange")
        let clients = GroupRecord(name: "Clientes", sortIndex: 2, colorName: "purple")
        let tProd = TagRecord(name: "produção", colorName: "pink")
        let tStg = TagRecord(name: "staging", colorName: "orange")
        let tCli = TagRecord(name: "cliente", colorName: "purple")
        [prod, staging, clients].forEach(context.insert)
        [tProd, tStg, tCli].forEach(context.insert)

        func add(_ alias: String, _ user: String, _ host: String, _ g: GroupRecord, _ t: TagRecord, _ ago: TimeInterval?, icon: String = "server.rack", fav: Bool = false) {
            let h = HostRecord(alias: alias, hostname: host, user: user, colorName: g.colorName)
            h.group = g
            h.tags = [t]
            h.iconName = icon
            h.isFavorite = fav
            h.lastConnectedAt = ago.map { now.addingTimeInterval(-$0) }
            context.insert(h)
        }
        add("prod-api-01", "deploy", "10.0.1.21", prod, tProd, 120, fav: true)
        add("prod-api-02", "deploy", "10.0.1.22", prod, tProd, 3600)
        add("prod-db-primary", "postgres", "10.0.2.10", prod, tProd, 86_400)
        add("prod-worker-03", "deploy", "10.0.1.33", prod, tProd, 6 * 86_400)
        add("staging-web", "deploy", "stg.acme.dev", staging, tStg, 3 * 3600)
        add("staging-db", "postgres", "10.1.2.10", staging, tStg, 9 * 86_400)
        add("ci-runner", "runner", "ci.acme.dev", staging, tStg, nil)
        add("loja-xpto-vps", "root", "203.0.113.42", clients, tCli, 5 * 86_400, icon: "globe")
        add("clinica-app", "deploy", "app.clinica.com.br", clients, tCli, 12 * 86_400, icon: "globe")
        add("agencia-wp", "www", "198.51.100.7", clients, tCli, 20 * 86_400, icon: "globe")
        try? context.save()
    }
}

/// Renderiza telas fora da tela (sem a barra de título/toolbar, que são do sistema). Usado pela ferramenta Snapshots.
public enum ScreenRenderer {
    @MainActor
    public static func renderRoot(container: ModelContainer, services: AppServices, size: CGSize, dark: Bool, selecting alias: String? = nil,
                                  inspector: Bool = false, quickSearch: Bool = false, list: Bool = false, keys: Bool = false) -> Data? {
        let id = alias.flatMap { a in (try? container.mainContext.fetch(FetchDescriptor<HostRecord>()))?.first { $0.alias == a }?.id }
        UserDefaults.standard.set(list ? "list" : "grid", forKey: "hostsViewMode")
        defer { UserDefaults.standard.removeObject(forKey: "hostsViewMode") }
        return render(RootView(initialSelection: id, showInspector: inspector, showQuickSearch: quickSearch, filter: keys ? .keys : .all)
            .lockOverlay()
            .modelContainer(container).environment(services), size: size, dark: dark)
    }

    @MainActor
    public static func renderSettings(services: AppServices, container: ModelContainer, tab: Int, dark: Bool) -> Data? {
        let views: [AnyView] = [AnyView(SettingsTabs.general), AnyView(SettingsTabs.terminal), AnyView(SettingsTabs.security), AnyView(SettingsTabs.shortcuts)]
        return render(views[tab].frame(width: 640).environment(services).modelContainer(container), size: CGSize(width: 640, height: 560), dark: dark)
    }

    /// Chave de exemplo no Secure Enclave (tela 17), usada pelos hosts de staging.
    @MainActor
    public static func seedSecureEnclaveKey(_ context: ModelContext) {
        let k = KeyRecord(name: "macbook-pro-se", keyType: "ecdsa-sha2-nistp256", fingerprint: "SHA256:Vt4mQ8xZ2cR7nB1kW9pL3sD6fH0jY5uE2aG4h7Ws1",
                          publicKey: "", hasPassphrase: false, requiresUserPresence: true, secretRef: "demo-se", originPath: nil)
        k.isSecureEnclave = true
        context.insert(k)
        if let hosts = try? context.fetch(FetchDescriptor<HostRecord>()) {
            for h in hosts where h.alias.hasPrefix("staging") || h.alias == "ci-runner" { h.identityFiles = [k.identityReference] }
        }
        try? context.save()
    }

    /// Barra de menus (19a) e busca flutuante (19b).
    @MainActor
    public static func renderMenuBar(container: ModelContainer, services: AppServices, dark: Bool) -> Data? {
        render(MenuBarContent().modelContainer(container).environment(services), size: CGSize(width: 280, height: 470), dark: dark)
    }

    @MainActor
    public static func renderLauncher(container: ModelContainer, services: AppServices, query: String, dark: Bool) -> Data? {
        render(LauncherView(onClose: {}, initialQuery: query).modelContainer(container).environment(services),
               size: CGSize(width: 600, height: 380), dark: dark)
    }

    /// Folha 16a (gerar chave).
    @MainActor
    public static func renderNewKey(container: ModelContainer, services: AppServices, dark: Bool) -> Data? {
        render(NewKeyForm(onCancel: {}, onCreated: { _ in }).modelContainer(container).environment(services),
               size: CGSize(width: 560, height: 470), dark: dark)
    }

    /// Folha 16b: uma instalada, uma em andamento e uma com o host fora do ar.
    @MainActor
    public static func renderInstallKey(container: ModelContainer, services: AppServices, dark: Bool) -> Data? {
        let ctx = container.mainContext
        let hosts = (try? ctx.fetch(FetchDescriptor<HostRecord>())) ?? []
        let g = try? KeyLibrary.generateNow(.ed25519, comment: "lucas@macbook-pro")
        guard let g, let h1 = hosts.first(where: { $0.alias == "prod-api-01" }), let h2 = hosts.first(where: { $0.alias == "prod-api-02" }),
              let h3 = hosts.first(where: { $0.alias == "prod-worker-03" }) else { return nil }
        let key = KeyRecord(name: "deploy_acme_2026", keyType: "ssh-ed25519", fingerprint: g.fingerprint, publicKey: g.publicKeyLine,
                            hasPassphrase: false, requiresUserPresence: true, secretRef: "demo", originPath: nil)
        let done = services.installKey(key, on: h1)
        let offline = services.installKey(key, on: h3)
        let pending = BatchRun(title: "x", command: "true", specs: [HostSpec.make(for: h2, library: hosts, config: nil)], mode: .parallel, manager: services.sessions)
        let deadline = Date().addingTimeInterval(3)
        while (done.isRunning || offline.isRunning) && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return render(InstallKeySheet(key: key, justCreated: true, preset: [h1.id: done, h2.id: pending, h3.id: offline], onDone: {})
                        .modelContainer(container).environment(services),
                      size: CGSize(width: 560, height: 560), dark: dark)
    }

    /// Túneis de exemplo da tela 15 (5 salvos; os 3 primeiros ligados).
    @MainActor
    public static func seedTunnels(_ context: ModelContext) -> [TunnelRecord] {
        let hosts = (try? context.fetch(FetchDescriptor<HostRecord>())) ?? []
        func id(_ alias: String) -> UUID { hosts.first { $0.alias == alias }?.id ?? UUID() }
        let items: [TunnelRecord] = [
            TunnelRecord(name: "Postgres de produção", hostID: id("prod-db-primary"), kind: "local", listenPort: 5433, targetHost: "10.0.2.10", targetPort: 5432),
            TunnelRecord(name: "Proxy SOCKS da rede interna", hostID: id("ci-runner"), kind: "dynamic", listenPort: 1080),
            TunnelRecord(name: "Postgres de staging", hostID: id("staging-db"), kind: "local", listenPort: 5434, targetHost: "localhost", targetPort: 5432),
            TunnelRecord(name: "Grafana interno", hostID: id("ci-runner"), kind: "local", listenPort: 3001, targetHost: "grafana.internal", targetPort: 3000),
            TunnelRecord(name: "Webhook para dev local", hostID: id("prod-api-01"), kind: "remote", listenPort: 9000, targetHost: "localhost", targetPort: 3000),
        ]
        items[1].keepInBackground = true
        items[4].openWithSession = false
        items.forEach(context.insert)
        try? context.save()
        return items
    }

    @MainActor
    public static func renderTunnels(container: ModelContainer, services: AppServices, start: [TunnelRecord], editing: UUID?, size: CGSize, dark: Bool) -> Data? {
        for t in start where !services.tunnels.state(t.id).isOn { services.startTunnel(TunnelDefinition(t)) }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline && start.contains(where: { services.tunnels.state($0.id) == .starting }) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2)) // eventos de conexão
        return render(TunnelsScreen(search: "", initialEditing: editing).modelContainer(container).environment(services), size: size, dark: dark)
    }

    /// Snippets de exemplo da tela 12.
    @MainActor
    public static func seedSnippets(_ context: ModelContext) {
        let items: [(String, String, String, [String: String], TimeInterval?)] = [
            ("Deploy da API", "cd /srv/api && git pull && docker compose up -d --build", "Deploy", [:], 86_400),
            ("Reiniciar serviço", "sudo systemctl restart {{serviço}}\nsudo systemctl status {{serviço}} --no-pager | head -5", "Deploy", ["serviço": "api"], 3 * 3600),
            ("Rollback de release", "./scripts/rollback.sh {{versão}}", "Deploy", [:], 14 * 86_400),
            ("Uso de disco", "df -h / && du -sh /var/log/* | sort -h | tail", "Diagnóstico", [:], 86_400),
            ("Logs da API (últimos 200)", "journalctl -u api -n 200 --no-pager", "Diagnóstico", [:], 7_200),
            ("Portas abertas", "sudo ss -tulpn", "Diagnóstico", [:], 5 * 86_400),
            ("Atualizar pacotes", "sudo apt update && sudo apt upgrade -y", "Manutenção", [:], 7 * 86_400),
        ]
        for (n, c, f, d, ago) in items {
            let s = SnippetRecord(name: n, command: c, folder: f)
            s.defaults = d
            s.requiresConfirmation = c.contains("sudo")
            s.lastUsedAt = ago.map { Date().addingTimeInterval(-$0) }
            context.insert(s)
        }
        try? context.save()
    }

    @MainActor
    public static func renderSnippets(container: ModelContainer, services: AppServices, selecting name: String, size: CGSize, dark: Bool) -> Data? {
        let id = (try? container.mainContext.fetch(FetchDescriptor<SnippetRecord>()))?.first { $0.name == name }?.id
        return render(SnippetsScreen(search: "", initialSelection: id).modelContainer(container).environment(services), size: size, dark: dark)
    }

    /// Folha 13 já executada nos hosts de produção de exemplo.
    @MainActor
    public static func renderBatch(container: ModelContainer, services: AppServices, snippet name: String, dark: Bool) -> Data? {
        let ctx = container.mainContext
        guard let snippet = (try? ctx.fetch(FetchDescriptor<SnippetRecord>()))?.first(where: { $0.name == name }) else { return nil }
        let hosts = ((try? ctx.fetch(FetchDescriptor<HostRecord>())) ?? []).filter { $0.alias.hasPrefix("prod") }.sorted { $0.alias < $1.alias }
        let run = services.run(snippet, on: hosts, command: SnippetTemplate.render(snippet.command, values: snippet.defaults).text, mode: .parallel)
        let deadline = Date().addingTimeInterval(3)
        while run.isRunning && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return render(RunSnippetSheet(snippet: snippet, initialRun: run).modelContainer(container).environment(services), size: CGSize(width: 960, height: 600), dark: dark)
    }

    @MainActor
    public static func renderSessionWithSnippets(_ sessionID: UUID, services: AppServices, container: ModelContainer, dark: Bool) -> Data? {
        let layout = services.layout(for: sessionID)
        layout.showingSnippets = true
        layout.showingFiles = false
        defer { layout.showingSnippets = false }
        return render(SessionWindow(sessionID: sessionID).environment(services).modelContainer(container), size: CGSize(width: 1100, height: 560), dark: dark)
    }

    /// Chaves de exemplo da tela 07 (só dados públicos; nada vai para o Keychain).
    @MainActor
    public static func seedKeys(_ context: ModelContext) {
        let k1 = KeyRecord(name: "id_ed25519", keyType: "ssh-ed25519", fingerprint: "SHA256:7Yq2bF0dLwX9aZr3mUj8sVt1QeKcH5nP0oG6iR4kP4w",
                           publicKey: "", hasPassphrase: false, requiresUserPresence: true, secretRef: "demo-1", originPath: nil)
        let k2 = KeyRecord(name: "deploy_acme", keyType: "ssh-ed25519", fingerprint: "SHA256:Qm3vT9aB4cD5eF6gH7iJ8kL9mN0oP1qR2sT3uV4pL2xA0c",
                           publicKey: "", hasPassphrase: false, requiresUserPresence: true, secretRef: "demo-2", originPath: nil)
        let k3 = KeyRecord(name: "cliente_xpto_rsa", keyType: "ssh-rsa", fingerprint: "SHA256:b8Hn2WzK1sE7dQ4rT6yU8iO0pA2sD4fG6hJ8kL0zK1sE7d",
                           publicKey: "", hasPassphrase: true, requiresUserPresence: false, secretRef: "demo-3", originPath: nil)
        [k1, k2, k3].forEach(context.insert)
        if let hosts = try? context.fetch(FetchDescriptor<HostRecord>()) {
            for h in hosts where h.alias.hasPrefix("prod") { h.identityFiles = [k2.identityReference] }
            for h in hosts where h.alias.hasPrefix("loja") { h.identityFiles = [k3.identityReference] }
        }
        try? context.save()
    }

    @MainActor
    public static func renderSession(_ sessionID: UUID, services: AppServices, size: CGSize, dark: Bool,
                                     showFiles: Bool = false, split: Bool = false) -> Data? {
        let layout = services.layout(for: sessionID)
        layout.showingFiles = showFiles
        if split, layout.panes.count == 1 {
            services.split(layout, axis: .horizontal)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        return render(SessionWindow(sessionID: sessionID).environment(services), size: size, dark: dark)
    }

    /// Diálogos 06a/06b ou de senha, conforme o estado da sessão.
    @MainActor
    public static func renderDialog(_ sessionID: UUID, services: AppServices, dark: Bool) -> Data? {
        guard let session = services.sessions.session(sessionID) else { return nil }
        let dialog: AnyView
        if case .needsPassword = session.state {
            dialog = AnyView(PasswordDialog(session: session, onCancel: {}))
        } else {
            dialog = AnyView(HostKeyDialog(session: session, onCancel: {}))
        }
        return render(dialog.background(DS.Background.elevated), size: nil, dark: dark)
    }

    @MainActor
    static func render<V: View>(_ view: V, size: CGSize?, dark: Bool) -> Data? {
        let root = view.environment(\.colorScheme, dark ? .dark : .light)
        let hosting = NSHostingView(rootView: size.map { AnyView(root.frame(width: $0.width, height: $0.height)) } ?? AnyView(root))
        hosting.frame = CGRect(origin: .zero, size: size ?? hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.15)); hosting.layoutSubtreeIfNeeded() }
        if size == nil { hosting.frame.size = hosting.fittingSize; hosting.layoutSubtreeIfNeeded() }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
