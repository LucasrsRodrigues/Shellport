import Foundation
import Observation
import SSHKit
import Storage

/// O que é preciso para conectar num host, já resolvido (sem tocar no SwiftData depois daqui).
public struct HostSpec: Sendable, Equatable {
    public let hostID: UUID
    public let alias: String
    /// Saltos (ProxyJump) e destino, nesta ordem.
    public let chain: [ResolvedHost]
    public let secretRef: String?
    /// Só oferecer as chaves do IdentityFile (modo "Chave" do inspector).
    public var identitiesOnly = false
    /// Chaves do Keychain do app usadas pelo destino (nome, referência no Keychain).
    public var keychainKeys: [KeychainKey] = []

    public struct KeychainKey: Sendable, Equatable {
        public let name: String
        public let secretRef: String
        public init(name: String, secretRef: String) { self.name = name; self.secretRef = secretRef }
    }

    public var target: ResolvedHost { chain[chain.count - 1] }
    public var address: String { "\(target.user)@\(target.hostname)" + (target.port == 22 ? "" : ":\(target.port)") }

    public init(hostID: UUID, alias: String, chain: [ResolvedHost], secretRef: String?) {
        self.hostID = hostID; self.alias = alias; self.chain = chain; self.secretRef = secretRef
    }

    /// Monta a cadeia: cada ProxyJump é procurado primeiro na biblioteca, depois no ~/.ssh/config.
    @MainActor
    public static func make(for host: HostRecord, library: [HostRecord], config: SSHConfig?, keys: [KeyRecord] = []) -> HostSpec {
        // Entradas "keychain:<id>" não são arquivos: viram chaves carregadas do Keychain na hora de conectar.
        func resolved(_ h: HostRecord) -> ResolvedHost {
            ResolvedHost(alias: h.alias, hostname: h.hostname, port: h.port, user: h.user,
                         identityFiles: h.identityFiles.filter { !$0.hasPrefix("keychain:") }, proxyJump: h.proxyJump)
        }
        var seen: Set<String> = [host.alias]
        var jumps: [ResolvedHost] = []
        for alias in host.proxyJump where seen.insert(alias).inserted {
            if let h = library.first(where: { $0.alias == alias }) {
                jumps.append(resolved(h))
            } else if let config {
                jumps.append(config.resolve(alias))
            } else {
                jumps.append(ResolvedHost(alias: alias, hostname: alias, user: NSUserName()))
            }
        }
        var spec = HostSpec(hostID: host.id, alias: host.alias, chain: jumps + [resolved(host)], secretRef: host.secretRef)
        spec.identitiesOnly = host.auth == .key && !host.identityFiles.isEmpty
        spec.keychainKeys = host.identityFiles.compactMap { ref in
            keys.first { $0.identityReference == ref }.map { KeychainKey(name: $0.name, secretRef: $0.secretRef) }
        }
        return spec
    }
}

/// Pedidos ao usuário que o núcleo não sabe desenhar (a interface implementa).
@MainActor
public protocol CredentialPrompter: AnyObject, Sendable {
    func passphrase(forKeyAt path: String) async -> String?
}

/// Uma sessão SSH com terminal. Estados seguem as telas 04, 06a e 06b do Figma.
@MainActor
@Observable
public final class Session: Identifiable {
    public enum State: Equatable {
        case connecting
        /// Primeira conexão: mostrar fingerprint e pedir confiança (06a).
        case needsTrust(HostKeyVerifier.Observation)
        /// A chave do servidor mudou: conexão bloqueada (06b).
        case hostKeyChanged(HostKeyVerifier.Observation, expected: [String])
        /// Nenhuma chave serviu: pedir senha.
        case needsPassword(reason: String)
        case connected
        case failed(String)
        case closed(String?)
    }

    public let id = UUID()
    public let spec: HostSpec
    public private(set) var state: State = .connecting
    public private(set) var report: ConnectReport?
    public private(set) var remoteTitle: String?
    public let openedAt = Date()

    /// Bytes do servidor, na ordem. Um único consumidor: o terminal da interface.
    public let output: AsyncStream<Data>
    private let outputContinuation: AsyncStream<Data>.Continuation

    @ObservationIgnored private weak var manager: SessionManager?
    @ObservationIgnored private var transport: (any SSHTransport)?
    @ObservationIgnored private var shell: ShellSession?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pendingPassword: String?
    @ObservationIgnored private var size = (cols: 80, rows: 24)
    /// Painel SFTP (Figma 05), aberto sob demanda e reaproveitado.
    public private(set) var files: FileBrowser?

    init(spec: HostSpec, manager: SessionManager) {
        self.spec = spec
        self.manager = manager
        (output, outputContinuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
    }

    public var title: String { spec.alias }

    // MARK: - Ações da interface

    public func send(_ data: Data) { shell?.send(data) }

    public func resize(cols: Int, rows: Int) {
        size = (cols, rows)
        shell?.resize(cols: cols, rows: rows)
    }

    public func setRemoteTitle(_ title: String) { remoteTitle = title }

    /// Confiar na chave nova (06a). `save` grava no ~/.ssh/known_hosts, como o OpenSSH.
    public func trust(save: Bool) {
        guard case .needsTrust(let obs) = state else { return }
        if save {
            do {
                try KnownHosts.append(host: obs.host, port: obs.port, keyType: obs.keyType, keyBlob: obs.keyBlob, to: manager?.knownHostsURL ?? KnownHosts.defaultURL)
            } catch {
                state = .failed("Não foi possível gravar no known_hosts: \(error.localizedDescription)")
                return
            }
        } else {
            // Vale para todas as sessões desta execução (painéis e ⌘T não perguntam de novo).
            manager?.trustedThisRun.append(obs)
        }
        start()
    }

    /// Tentar de novo com senha (depois das chaves). `save` guarda no Keychain com Touch ID.
    public func retry(password: String, save: Bool) {
        guard !password.isEmpty else { return }
        pendingPassword = password
        if save, let manager {
            do {
                let ref = try manager.vault.store(Data(password.utf8), label: spec.alias, requireUserPresence: true)
                manager.onSecretSaved?(spec.hostID, ref)
            } catch {
                // Não salvar não impede a conexão; só avisa no terminal.
                outputContinuation.yield(Data("\r\n[não foi possível salvar a senha no Keychain: \(error)]\r\n".utf8))
            }
        }
        start()
    }

    public func reconnect() { start() }

    /// Abre (uma vez) o SFTP da sessão. Só funciona conectado.
    @discardableResult
    public func openFiles() async -> FileBrowser? {
        if let files { return files }
        guard let transport else { return nil }
        do {
            let browser = FileBrowser(fileSystem: try await transport.openFileSystem())
            files = browser
            await browser.start()
            return browser
        } catch {
            outputContinuation.yield(Data("\r\n[SFTP indisponível neste servidor: \(error)]\r\n".utf8))
            return nil
        }
    }

    public func close() {
        task?.cancel()
        if let files { Task { await files.close() } }
        files = nil
        shell?.close()
        let t = transport
        transport = nil
        shell = nil
        Task { await t?.close() }
        if case .connected = state { state = .closed(nil) }
        outputContinuation.finish()
        manager?.forget(self)
    }

    // MARK: - Conexão

    func start() {
        task?.cancel()
        state = .connecting
        guard let manager else { return }
        let spec = spec
        let connector = manager.connector
        let vault = manager.vault
        let knownURL = manager.knownHostsURL
        let extraTrust = manager.trustedThisRun
        let typedPassword = pendingPassword
        let prompter = manager.prompter
        let (cols, rows) = size

        task = Task { [weak self] in
            let (options, known) = await SessionManager.prepare(spec: spec, typedPassword: typedPassword, vault: vault,
                                                                prompter: prompter, knownHostsURL: knownURL, extraTrust: extraTrust)

            do {
                let (transport, report) = try await connector.connect(chain: spec.chain, knownHosts: known, options: options)
                guard let self, !Task.isCancelled else { await transport.close(); return }
                self.transport = transport
                self.report = report
                self.state = .connected
                self.pendingPassword = nil
                manager.onConnected?(spec.hostID)
                let shell = transport.openShell(cols: cols, rows: rows, term: "xterm-256color")
                self.shell = shell
                for await chunk in shell.output { self.outputContinuation.yield(chunk) }
                if case .connected = self.state {
                    self.state = .closed(shell.error.map { "\($0)" })
                }
                self.shell = nil
                await transport.close()
                self.transport = nil
            } catch let e as SSHConnectError {
                guard let self, !Task.isCancelled else { return }
                if let rejection = e.hostKeyRejection {
                    switch rejection.observation.status {
                    case .unknown: self.state = .needsTrust(rejection.observation)
                    case .mismatch(let expected): self.state = .hostKeyChanged(rejection.observation, expected: expected)
                    case .trusted: self.state = .failed(e.description)
                    }
                } else if e.isAuthenticationFailure {
                    self.state = .needsPassword(reason: typedPassword == nil
                        ? "Nenhuma chave foi aceita para \(spec.target.user)@\(spec.target.hostname)."
                        : "Senha recusada.")
                    self.pendingPassword = nil
                } else {
                    self.state = .failed(e.description)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed("\(error)")
            }
        }
    }
}

/// Abre e acompanha as sessões. Um por app; a interface observa `sessions`.
@MainActor
@Observable
public final class SessionManager {
    public private(set) var sessions: [UUID: Session] = [:]

    @ObservationIgnored let connector: any SSHConnector
    @ObservationIgnored let vault: any SecretVault
    @ObservationIgnored let knownHostsURL: URL
    @ObservationIgnored public weak var prompter: CredentialPrompter?
    /// Chaves confiadas sem gravar no known_hosts (só enquanto o app está aberto).
    @ObservationIgnored var trustedThisRun: [HostKeyVerifier.Observation] = []
    /// Conectou: a interface atualiza o "último acesso" no banco.
    @ObservationIgnored public var onConnected: ((UUID) -> Void)?
    /// Senha salva no Keychain: a interface grava a referência no host.
    @ObservationIgnored public var onSecretSaved: ((UUID, String) -> Void)?

    public init(connector: any SSHConnector = CitadelConnector(),
                vault: any SecretVault = KeychainVault(),
                knownHostsURL: URL = KnownHosts.defaultURL) {
        self.connector = connector
        self.vault = vault
        self.knownHostsURL = knownHostsURL
    }

    /// Opções de conexão para um host: senha salva e chaves do Keychain (com Touch ID, fora da main),
    /// pedido de passphrase e known_hosts (mais o que foi confiado só nesta execução).
    /// Usado pelas sessões e pela execução de snippets em vários hosts.
    static func prepare(spec: HostSpec, typedPassword: String?, vault: any SecretVault, prompter: CredentialPrompter?,
                        knownHostsURL: URL, extraTrust: [HostKeyVerifier.Observation]) async -> (ConnectOptions, KnownHosts) {
        var options = ConnectOptions()
        options.trust = .strict
        options.identitiesOnly = spec.identitiesOnly
        options.passphrase = { path in
            // Chamado fora da main (NIO ou tarefa solta): pede ao usuário na main e espera a resposta.
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var answer: String?
            Task { @MainActor in
                answer = await prompter?.passphrase(forKeyAt: path)
                done.signal()
            }
            done.wait()
            return answer
        }
        if let typedPassword {
            options.password = typedPassword
        } else if let ref = spec.secretRef {
            options.password = await Task.detached {
                (try? vault.read(ref: ref, reason: "conectar em \(spec.alias)")).flatMap { String(data: $0, encoding: .utf8) }
            }.value
        }
        let passphrase = options.passphrase
        for k in spec.keychainKeys {
            let key: LoadedKey? = await Task.detached {
                guard let data = try? vault.read(ref: k.secretRef, reason: "usar a chave \(k.name)"),
                      let text = String(data: data, encoding: .utf8) else { return nil }
                return try? KeyLoader.load(text: text, label: k.name, passphrase: passphrase)
            }.value
            if let key { options.extraKeys.append(key) }
        }
        var known = KnownHosts(contents: (try? String(contentsOf: knownHostsURL, encoding: .utf8)) ?? "")
        for o in extraTrust { known = known.adding(host: o.host, port: o.port, keyType: o.keyType, keyBlob: o.keyBlob) }
        return (options, known)
    }

    @discardableResult
    public func open(_ spec: HostSpec) -> Session {
        let session = Session(spec: spec, manager: self)
        sessions[session.id] = session
        session.start()
        return session
    }

    public func session(_ id: UUID) -> Session? { sessions[id] }

    func forget(_ session: Session) {
        sessions[session.id] = nil
    }
}
