import AppKit
import Core
import DesignSystem
import SwiftUI
import TerminalKit

/// Janela/aba de sessão (Figma 04 e 05): barra da sessão, painéis de terminal e painel SFTP.
struct SessionWindow: View {
    let sessionID: UUID?
    @Environment(AppServices.self) private var services

    var body: some View {
        if let root = sessionID, services.sessions.session(root) != nil || services.hasLayout(root) {
            SessionWindowContent(layout: services.layout(for: root))
                .background(WindowAccessor { window in
                    window.tabbingMode = .preferred
                    window.tabbingIdentifier = WindowAccessor.tabGroup
                } onClose: {
                    services.closeWindow(root)
                })
        } else {
            ContentUnavailableView("Sessão encerrada", systemImage: "terminal", description: Text("Abra de novo pela lista de hosts."))
                .frame(minWidth: 480, minHeight: 300)
        }
    }
}

private struct SessionWindowContent: View {
    @Bindable var layout: PaneLayout
    @Environment(AppServices.self) private var services
    @Environment(\.openWindow) private var openWindow

    private var active: Session? { services.sessions.session(layout.active) }

    var body: some View {
        VStack(spacing: 0) {
            if let active { SessionBar(session: active, layout: layout) }
            Divider()
            HSplitView {
                panes
                    .frame(minWidth: 360)
                if layout.showingFiles, let active {
                    FilesPane(session: active) { layout.showingFiles = false }
                        .frame(minWidth: 320, idealWidth: 470, maxWidth: 760)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 380)
        .navigationTitle(active?.title ?? "Sessão")
        .navigationSubtitle(active.map { $0.remoteTitle ?? $0.spec.address } ?? "")
        .focusedSceneValue(\.sessionCommands, SessionCommands(
            newSessionSameHost: {
                if let spec = active?.spec { openWindow(id: "session", value: services.reopen(spec)) }
            },
            splitSideBySide: layout.panes.count < PaneLayout.maxPanes ? { services.split(layout, axis: .horizontal) } : nil,
            splitStacked: layout.panes.count < PaneLayout.maxPanes ? { services.split(layout, axis: .vertical) } : nil,
            closePane: layout.panes.count > 1 ? { services.closePane(layout, layout.active) } : nil,
            toggleFiles: { layout.showingFiles.toggle() },
            toggleSnippets: { layout.showingSnippets.toggle() },
            saveSelectionAsSnippet: {
                guard let s = active else { return }
                layout.snippetDraft = services.terminal(for: s).selectedText() ?? ""
            }
        ))
        .overlay(alignment: .top) {
            if layout.showingSnippets, let active {
                SessionSnippetPalette(session: active, layout: layout)
                    .padding(.top, 44)
            }
        }
        .sheet(item: Binding(get: { layout.snippetDraft.map(DraftText.init) }, set: { layout.snippetDraft = $0?.text })) { draft in
            SaveSnippetSheet(command: draft.text)
        }
    }

    @ViewBuilder private var panes: some View {
        let views = ForEach(layout.panes, id: \.self) { id in
            if let s = services.sessions.session(id) {
                PaneView(session: s, terminal: services.terminal(for: s),
                         isActive: layout.panes.count > 1 && id == layout.active,
                         focus: { layout.active = id },
                         close: { layout.panes.count > 1 ? services.closePane(layout, id) : closeWindow() })
            }
        }
        if layout.axis == .horizontal { HSplitView { views } } else { VSplitView { views } }
    }

    private func closeWindow() {
        NSApp.keyWindow?.performClose(nil)
    }
}

/// Um painel: terminal + estados (conectando, falha, encerrada) + diálogos.
private struct PaneView: View {
    @Bindable var session: Session
    let terminal: TerminalController
    let isActive: Bool
    let focus: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            TerminalSurface(controller: terminal)
            if isActive { Rectangle().fill(DS.accent).frame(height: 2) }
            overlay
        }
        .frame(minWidth: 220, minHeight: 120)
        .onAppear { terminal.onFocus = focus }
        .sheet(isPresented: .constant(isTrustState)) { HostKeyDialog(session: session, onCancel: close) }
        .sheet(isPresented: .constant(isPasswordState)) { PasswordDialog(session: session, onCancel: close) }
        .onChange(of: session.state) { _, new in
            switch new {
            case .connected: terminal.focus()
            case .closed(let reason): terminal.printLocal("\n\u{1b}[2m[sessão encerrada\(reason.map { ": \($0)" } ?? "")]\u{1b}[0m\n")
            default: break
            }
        }
    }

    private var isTrustState: Bool {
        switch session.state {
        case .needsTrust, .hostKeyChanged: true
        default: false
        }
    }

    private var isPasswordState: Bool {
        if case .needsPassword = session.state { return true }
        return false
    }

    @ViewBuilder private var overlay: some View {
        switch session.state {
        case .connecting:
            StateCard {
                ProgressView().controlSize(.small)
                Text("Conectando a \(session.spec.address)" + (session.spec.chain.count > 1 ? " via \(session.spec.chain.dropLast().map(\.alias).joined(separator: " → "))" : "") + "…")
                    .foregroundStyle(DS.Label.secondary)
            }
            .frame(maxHeight: .infinity)
        case .failed(let message):
            StateCard {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Status.warning).font(.title2)
                Text("Não foi possível conectar").font(.headline)
                Text(message).font(.callout).foregroundStyle(DS.Label.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                HStack {
                    Button("Fechar", action: close)
                    Button("Tentar de novo") { session.reconnect() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .frame(maxHeight: .infinity)
        case .closed:
            VStack {
                Spacer()
                HStack(spacing: DS.Space.l) {
                    Text("Sessão encerrada").foregroundStyle(DS.Label.secondary)
                    Button("Reconectar") { session.reconnect() }.keyboardShortcut("r")
                    Button("Fechar", action: close)
                }
                .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.m)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, DS.Space.xxl)
            }
        default:
            EmptyView()
        }
    }
}

/// Cartão centralizado para estados (conectando, falha).
private struct StateCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: DS.Space.m) { content }
            .padding(DS.Space.xxxl)
            .frame(maxWidth: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Barra fina da sessão (Figma 04): cadeado, endereço, salto, autenticação, dividir e SFTP.
private struct SessionBar: View {
    let session: Session
    @Bindable var layout: PaneLayout
    @Environment(AppServices.self) private var services

    var body: some View {
        HStack(spacing: DS.Space.l) {
            Image(systemName: connected ? "lock.fill" : "lock.open")
                .foregroundStyle(connected ? AnyShapeStyle(DS.Status.online) : AnyShapeStyle(DS.Label.tertiary))
                .font(.caption)
            Text(session.spec.address).font(DS.Mono.small.weight(.medium))
            if session.spec.chain.count > 1 {
                Label("via \(session.spec.chain.dropLast().map(\.alias).joined(separator: " → "))", systemImage: "link")
                    .font(.subheadline).foregroundStyle(DS.Label.secondary)
            }
            if let auth = authSummary {
                Text(auth).font(.subheadline).foregroundStyle(DS.Label.tertiary)
            }
            Spacer()
            Button { services.split(layout, axis: .horizontal) } label: { Image(systemName: "rectangle.split.2x1") }
                .buttonStyle(.borderless)
                .disabled(layout.panes.count >= PaneLayout.maxPanes)
                .help("Dividir lado a lado (⌘D)")
            Button { services.split(layout, axis: .vertical) } label: { Image(systemName: "rectangle.split.1x2") }
                .buttonStyle(.borderless)
                .disabled(layout.panes.count >= PaneLayout.maxPanes)
                .help("Dividir empilhado (⇧⌘D)")
            Button { layout.showingFiles.toggle() } label: {
                Label("SFTP", systemImage: "folder").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.xs)
            .background(layout.showingFiles ? AnyShapeStyle(DS.accent.opacity(0.15)) : AnyShapeStyle(DS.Fill.control), in: RoundedRectangle(cornerRadius: DS.Radius.sm))
            .disabled(!connected)
            .help("Painel de arquivos (⇧⌘F)")
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(DS.Background.window)
    }

    private var connected: Bool { session.state == .connected }

    private var authSummary: String? {
        guard connected, let last = session.report?.authAttempts.last?.replacingOccurrences(of: " ✓", with: "") else { return nil }
        let parts = last.split(separator: ":", maxSplits: 2).map(String.init)
        switch parts.first {
        case "agent": return "agent · \(parts.last ?? "")"
        case "publickey": return "chave · \(parts.last ?? "")"
        case "password": return "senha"
        default: return nil
        }
    }
}

/// Acesso à NSWindow por trás de uma view SwiftUI (abas nativas e fechamento).
struct WindowAccessor: NSViewRepresentable {
    static let tabGroup = "app.sshclient.dev.main"
    var configure: @MainActor (NSWindow) -> Void
    var onClose: (@MainActor @Sendable () -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let window = v.window else { return }
            configure(window)
            if let onClose {
                context.coordinator.token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { onClose() }
                }
            }
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var token: NSObjectProtocol?
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
}

struct DraftText: Identifiable {
    let text: String
    var id: String { text }
}
