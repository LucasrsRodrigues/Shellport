import AppKit
import DesignSystem
import LocalAuthentication
import Observation
import SwiftUI

/// Chaves dos Ajustes (UserDefaults).
enum AppSettings {
    /// Touch ID: false = a cada conexão; true = uma vez por sessão do app.
    static let touchIDOncePerSession = "security.touchIDOncePerSession"
    /// Bloquear após N minutos sem uso (0 = nunca).
    static let lockAfterMinutes = "security.lockAfterMinutes"
    /// Bloquear quando a tela do Mac bloquear ou o Mac dormir.
    static let lockWithScreen = "security.lockWithScreen"
    /// Duplo clique no host: "tab" ou "window".
    static let connectIn = "general.connectIn"
    /// Abrir o painel SFTP junto com a sessão.
    static let openFilesWithSession = "general.openFilesWithSession"
    /// Intervalo da sonda de status em segundos (0 = desligado). Padrão 300.
    static let statusInterval = "status.interval"
}

/// Bloqueio do app (Figma 11): por inatividade, junto com a tela do Mac ou pelo menu (⌃⌘L).
@MainActor
@Observable
public final class AppLock {
    public private(set) var isLocked = false
    /// Pedir Touch ID assim que bloquear (desligado nos snapshots).
    @ObservationIgnored public var promptsAutomatically = true
    @ObservationIgnored var onLock: (() -> Void)?
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Regra pura (testável): bloqueia se passou do limite sem uso.
    nonisolated static func shouldLock(now: Date, lastActivity: Date, minutes: Int) -> Bool {
        minutes > 0 && now.timeIntervalSince(lastActivity) >= Double(minutes) * 60
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { self?.lastActivity = Date() }
            return event
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self else { return }
                let minutes = UserDefaults.standard.object(forKey: AppSettings.lockAfterMinutes) as? Int ?? 15
                if !self.isLocked, Self.shouldLock(now: Date(), lastActivity: self.lastActivity, minutes: minutes) { self.lock() }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if UserDefaults.standard.object(forKey: AppSettings.lockWithScreen) as? Bool ?? true { self?.lock() }
                }
            })
        }
    }

    public func lock() {
        guard !isLocked else { return }
        isLocked = true
        onLock?()
        // Tira o foco dos terminais para o teclado não chegar ao servidor com o app bloqueado.
        for w in NSApp.windows { w.makeFirstResponder(nil) }
    }

    /// Touch ID, Apple Watch ou senha do Mac.
    public func unlock() async {
        let context = LAContext()
        context.localizedCancelTitle = "Cancelar"
        do {
            if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "desbloquear o Shellport") {
                isLocked = false
                lastActivity = Date()
            }
        } catch {
            // Cancelado: continua bloqueado.
        }
    }
}

/// Cobertura de bloqueio para qualquer janela do app.
struct LockOverlay: ViewModifier {
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content
            // Bloqueado, o conteúdo some de verdade (opacidade 0), em vez de só desfocado:
            // nomes de host, endereços e o terminal não podem aparecer atrás do cartão.
            .opacity(services.lock.isLocked ? 0 : 1)
            .allowsHitTesting(!services.lock.isLocked)
            .accessibilityHidden(services.lock.isLocked)
            .overlay {
                if services.lock.isLocked {
                    ZStack {
                        Rectangle().fill(DS.Background.content).ignoresSafeArea()
                        VStack(spacing: DS.Space.l) {
                            Image(systemName: "touchid").font(.system(size: 46)).foregroundStyle(DS.Status.offline)
                            Text("Bloqueado").font(.title2.weight(.semibold))
                            Text("Use o Touch ID para ver seus hosts e voltar às sessões abertas. As sessões continuam conectadas.")
                                .multilineTextAlignment(.center).foregroundStyle(DS.Label.secondary).frame(maxWidth: 300)
                            Button("Desbloquear") { Task { await services.lock.unlock() } }
                                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        }
                        .padding(.horizontal, 40).padding(.vertical, 32)
                        .background(DS.Background.elevated, in: RoundedRectangle(cornerRadius: 18))
                        .shadow(color: .black.opacity(0.2), radius: 24, y: 12)
                    }
                    .task { if services.lock.promptsAutomatically { await services.lock.unlock() } }
                }
            }
    }
}

extension View {
    func lockOverlay() -> some View { modifier(LockOverlay()) }
}
