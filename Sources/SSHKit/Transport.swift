@preconcurrency import Citadel
import Foundation
import NIOCore
@preconcurrency import NIOSSH

/// Fronteira entre o app e a biblioteca SSH. A interface só conhece este protocolo;
/// trocar Citadel por libssh2 (plano B) significa escrever outra implementação.
public protocol SSHTransport: AnyObject, Sendable {
    func exec(_ command: String) async throws -> (output: Data, exitCode: Int)
    /// Executa sem terminal e devolve a saída (stdout + stderr na ordem em que chegaram, até `limit`)
    /// e o código de saída, mesmo quando o comando falha.
    func run(_ command: String, limit: Int) async throws -> CommandResult
    /// Executa e só conta bytes recebidos (para medir vazão sem guardar a saída).
    func execCountingBytes(_ command: String) async throws -> Int
    func listDirectory(_ path: String) async throws -> [RemoteEntry]
    func upload(_ data: Data, to path: String) async throws
    func download(_ path: String) async throws -> Data
    func remove(_ path: String) async throws
    func openShell(cols: Int, rows: Int, term: String) -> ShellSession
    /// Canal SFTP próprio, aberto uma vez e reaproveitado pelo painel de arquivos.
    func openFileSystem() async throws -> any RemoteFileSystem
    /// Abre um túnel (-L, -R ou -D) nesta conexão. Padrão: não suportado.
    func forward(_ spec: ForwardSpec, onEvent: @escaping @Sendable (ForwardEvent) -> Void) async throws -> any ActiveForward
    /// Avisado uma vez quando a conexão cai. Padrão: nunca avisa.
    func onDisconnect(_ handler: @escaping @Sendable () -> Void)
    func close() async
}

public struct CommandResult: Sendable, Equatable {
    public let output: Data
    public let exitCode: Int
    /// A saída passou do limite e foi cortada.
    public let truncated: Bool
    public init(output: Data, exitCode: Int, truncated: Bool = false) {
        self.output = output; self.exitCode = exitCode; self.truncated = truncated
    }
}

public struct RemoteEntry: Sendable, Equatable {
    public let name: String
    public let longname: String
}

/// Opções de conexão vindas do app (ou da linha de comando do probe).
public struct ConnectOptions: Sendable {
    public var trust: TrustPolicy = .strict
    /// Senha do host de destino (usada depois das chaves).
    public var password: String?
    /// Senhas dos saltos (ProxyJump), por alias.
    public var passwords: [String: String] = [:]
    public var passphrase: @Sendable (String) -> String? = { _ in nil }
    public var timeoutSeconds: Int64 = 15
    /// Usa o ssh-agent (SSH_AUTH_SOCK) antes das chaves em arquivo.
    public var useAgent = true
    /// Agent explícito (testes); nil = SSH_AUTH_SOCK.
    public var agent: SSHAgentClient?
    /// Como o IdentitiesOnly do OpenSSH: com IdentityFile explícito, só oferece essas chaves.
    public var identitiesOnly = false
    /// Chaves já carregadas em memória (do Keychain do app), oferecidas ao destino antes dos arquivos.
    public var extraKeys: [LoadedKey] = []
    public init() {}
}

/// Métricas e diagnóstico de uma conexão, para o relatório da Fase 0.
public struct ConnectReport: Sendable {
    public var hops: [String] = []
    public var hostKey: HostKeyVerifier.Observation?
    public var authAttempts: [String] = []
    public var keyWarnings: [String] = []
    public var connectSeconds: Double = 0
    public init() {}
}

public enum SSHConnectError: Error, CustomStringConvertible {
    /// O servidor recusou todas as credenciais (vale pedir senha ou outra chave).
    public var isAuthenticationFailure: Bool {
        switch self {
        case .noCredentials: true
        case .failed(_, let underlying, _): !(underlying is HostKeyVerifier.Rejected) && isAuthFailure(underlying)
        }
    }

    /// A chave do servidor foi recusada (desconhecida ou alterada).
    public var hostKeyRejection: HostKeyVerifier.Rejected? {
        if case .failed(_, let underlying as HostKeyVerifier.Rejected, _) = self { return underlying }
        return nil
    }

    case noCredentials(host: String, warnings: [String])
    case failed(host: String, underlying: Error, report: ConnectReport)

    public var description: String {
        switch self {
        case .noCredentials(let h, let w):
            return "\(h): nenhuma chave utilizável e nenhuma senha. " + w.joined(separator: "; ")
        case .failed(let h, let e, _):
            return "\(h): \(e)"
        }
    }
}

/// Abre conexões. O app depende deste protocolo, não do Citadel (testes usam um falso).
public protocol SSHConnector: Sendable {
    func connect(chain: [ResolvedHost], knownHosts: KnownHosts, options: ConnectOptions) async throws -> (any SSHTransport, ConnectReport)
}

public struct CitadelConnector: SSHConnector {
    public init() {}
    public func connect(chain: [ResolvedHost], knownHosts: KnownHosts, options: ConnectOptions) async throws -> (any SSHTransport, ConnectReport) {
        let (t, r) = try await CitadelTransport.connect(chain: chain, knownHosts: knownHosts, options: options)
        return (t, r)
    }
}

public final class CitadelTransport: SSHTransport, @unchecked Sendable {
    let client: SSHClient
    let parents: [SSHClient] // jump hosts mantidos vivos enquanto a sessão existe

    init(client: SSHClient, parents: [SSHClient]) {
        self.client = client
        self.parents = parents
    }

    /// Conecta no host (passando pelos ProxyJump do config, se houver).
    public static func connect(
        to host: ResolvedHost,
        config: SSHConfig,
        knownHosts: KnownHosts,
        options: ConnectOptions
    ) async throws -> (CitadelTransport, ConnectReport) {
        try await connect(chain: host.proxyJump.map { config.resolve($0) } + [host], knownHosts: knownHosts, options: options)
    }

    /// Conecta passando pelos saltos em ordem; o último elemento é o destino.
    public static func connect(
        chain: [ResolvedHost],
        knownHosts: KnownHosts,
        options: ConnectOptions
    ) async throws -> (CitadelTransport, ConnectReport) {
        precondition(!chain.isEmpty, "cadeia vazia")
        let host = chain[chain.count - 1]
        var report = ConnectReport()
        let start = ContinuousClock.now
        var clients: [SSHClient] = []
        do {
            for hop in chain {
                report.hops.append("\(hop.user)@\(hop.hostname):\(hop.port)")
                var warnings: [String] = []
                let isTarget = clients.count == chain.count - 1
                var hopOptions = options
                if !isTarget { hopOptions.extraKeys = [] }
                let credentials = Self.credentials(for: hop, options: hopOptions, password: options.passwords[hop.alias] ?? (isTarget ? options.password : nil), warnings: &warnings)
                report.keyWarnings += warnings
                guard !credentials.isEmpty else {
                    throw SSHConnectError.noCredentials(host: hop.alias, warnings: warnings)
                }
                let auth = SequentialAuth(username: hop.user, credentials: credentials, passphrase: options.passphrase)
                let verifier = HostKeyVerifier(host: hop.hostname, port: hop.port, knownHosts: knownHosts, policy: options.trust)
                var settings = SSHClientSettings(
                    host: hop.hostname,
                    port: hop.port,
                    authenticationMethod: { .custom(auth) },
                    hostKeyValidator: .custom(verifier)
                )
                settings.connectTimeout = .seconds(options.timeoutSeconds)
                do {
                    let client: SSHClient
                    if let parent = clients.last {
                        client = try await parent.jump(to: settings)
                    } else {
                        client = try await SSHClient.connect(to: settings)
                    }
                    clients.append(client)
                    var attempts = auth.attemptedSnapshot
                    if !attempts.isEmpty { attempts[attempts.count - 1] += " ✓" }
                    report.authAttempts += attempts
                    report.hostKey = verifier.observation
                    report.keyWarnings += auth.warningsSnapshot
                } catch {
                    report.hostKey = verifier.observation ?? report.hostKey
                    report.authAttempts += auth.attemptedSnapshot.map { $0 + " ✗" }
                    report.keyWarnings += auth.warningsSnapshot
                    throw error
                }
            }
        } catch let e as SSHConnectError {
            for c in clients.reversed() { try? await c.close() }
            throw e
        } catch {
            for c in clients.reversed() { try? await c.close() }
            report.connectSeconds = (ContinuousClock.now - start).seconds
            throw SSHConnectError.failed(host: host.alias, underlying: error, report: report)
        }
        report.connectSeconds = (ContinuousClock.now - start).seconds
        let target = clients.removeLast()
        return (CitadelTransport(client: target, parents: clients), report)
    }

    /// Fila de credenciais na ordem do OpenSSH: agent (as que batem com IdentityFile primeiro),
    /// depois arquivos que o agent não tem, depois senha.
    static func credentials(for host: ResolvedHost, options: ConnectOptions, password: String?, warnings: inout [String]) -> [Credential] {
        let explicit = !host.identityFiles.isEmpty
        let files = (explicit ? host.identityFiles : KeyLoader.defaultIdentityFiles).filter { path in
            let exists = FileManager.default.fileExists(atPath: path)
            if !exists && explicit { warnings.append("IdentityFile não encontrado: \(path)") }
            return exists
        }
        let filePubs = Dictionary(files.compactMap { p in KeyLoader.publicBlob(forPrivateKeyAt: p).map { ($0, p) } }, uniquingKeysWith: { a, _ in a })

        var out: [Credential] = []
        var inAgent = Set<Data>()
        // Modo "Chave" apontando só para chaves do Keychain do app: nada de agent nem ~/.ssh/id_*.
        let onlyExtra = options.identitiesOnly && !explicit && !options.extraKeys.isEmpty
        if !onlyExtra, options.useAgent, let agent = options.agent ?? SSHAgentClient.fromEnvironment() {
            do {
                var ids = try agent.identities()
                // Com IdentityFile explícito, as chaves correspondentes vão primeiro (como o OpenSSH).
                ids.sort { (filePubs[$0.blob] != nil ? 0 : 1) < (filePubs[$1.blob] != nil ? 0 : 1) }
                if options.identitiesOnly && explicit { ids = ids.filter { filePubs[$0.blob] != nil } }
                for id in ids {
                    guard let key = id.privateKey(using: agent) else {
                        warnings.append("agent: tipo \(id.keyType) não suportado (\(id.comment))")
                        continue
                    }
                    inAgent.insert(id.blob)
                    let kind = id.keyType == "ssh-rsa" ? "rsa-sha2-512" : id.keyType
                    out.append(.agent(label: "agent:\(kind):\(id.comment.isEmpty ? "sem-nome" : id.comment)", key: key))
                }
            } catch {
                warnings.append("agent: \(error)")
            }
        }
        for key in options.extraKeys {
            out.append(.loaded(label: "keychain:\(key.kind):\((key.path as NSString).lastPathComponent)", key: key.privateKey))
            if let legacy = key.legacyFallback {
                out.append(.loaded(label: "keychain:ssh-rsa(sha1):\((key.path as NSString).lastPathComponent)", key: legacy))
            }
        }
        for path in files where !onlyExtra {
            if let pub = KeyLoader.publicBlob(forPrivateKeyAt: path), inAgent.contains(pub) { continue } // o agent já ofereceu
            out.append(.file(path: path))
        }
        if let pw = password { out.append(.password(pw)) }
        return out
    }

    // MARK: - SSHTransport

    public func exec(_ command: String) async throws -> (output: Data, exitCode: Int) {
        do {
            let buffer = try await client.executeCommand(command, mergeStreams: true)
            return (Data(buffer.readableBytesView), 0)
        } catch let failed as SSHClient.CommandFailed {
            return (Data(), failed.exitCode)
        }
    }

    public func run(_ command: String, limit: Int = 1_048_576) async throws -> CommandResult {
        var out = Data()
        var truncated = false
        func take(_ b: ByteBuffer) {
            guard out.count < limit else { truncated = true; return }
            let bytes = Data(b.readableBytesView)
            if out.count + bytes.count > limit { out.append(bytes.prefix(limit - out.count)); truncated = true } else { out.append(bytes) }
        }
        do {
            let stream = try await client.executeCommandStream(command)
            for try await chunk in stream {
                switch chunk {
                case .stdout(let b), .stderr(let b): take(b)
                }
            }
            return CommandResult(output: out, exitCode: 0, truncated: truncated)
        } catch let failed as SSHClient.CommandFailed {
            return CommandResult(output: out, exitCode: failed.exitCode, truncated: truncated)
        }
    }

    public func execCountingBytes(_ command: String) async throws -> Int {
        var total = 0
        let stream = try await client.executeCommandStream(command)
        for try await chunk in stream {
            switch chunk {
            case .stdout(let b), .stderr(let b): total += b.readableBytes
            }
        }
        return total
    }

    public func listDirectory(_ path: String) async throws -> [RemoteEntry] {
        try await client.withSFTP { sftp in
            try await sftp.listDirectory(atPath: path)
                .flatMap(\.components)
                .map { RemoteEntry(name: $0.filename, longname: $0.longname) }
        }
    }

    public func upload(_ data: Data, to path: String) async throws {
        let bytes = [UInt8](data)
        try await client.withSFTP { sftp in
            try await sftp.withFile(filePath: path, flags: [.write, .create, .truncate]) { file in
                // Blocos de 32 KB: limite seguro para servidores SFTP antigos.
                var offset = 0
                while offset < bytes.count {
                    let end = min(offset + 32_768, bytes.count)
                    try await file.write(ByteBuffer(bytes: bytes[offset..<end]), at: UInt64(offset))
                    offset = end
                }
            }
        }
    }

    public func download(_ path: String) async throws -> Data {
        try await client.withSFTP { sftp in
            try await sftp.withFile(filePath: path, flags: .read) { file in
                Data(try await file.readAll().readableBytesView)
            }
        }
    }

    public func remove(_ path: String) async throws {
        try await client.withSFTP { sftp in try await sftp.remove(at: path) }
    }

    public func openShell(cols: Int, rows: Int, term: String = "xterm-256color") -> ShellSession {
        let session = ShellSession()
        let client = self.client
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: term,
            terminalCharacterWidth: cols,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: .init([.ECHO: 1])
        )
        Task {
            do {
                try await client.withPTY(request) { inbound, outbound in
                    let writer = UncheckedBox(outbound)
                    let reader = UncheckedBox(inbound)
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for try await chunk in reader.value {
                                switch chunk {
                                case .stdout(let b), .stderr(let b): session.emit(Data(b.readableBytesView))
                                }
                            }
                        }
                        group.addTask {
                            for await input in session.inputs {
                                switch input {
                                case .data(let d): try await writer.value.write(ByteBuffer(bytes: d))
                                case .resize(let c, let r): try await writer.value.changeSize(cols: c, rows: r, pixelWidth: 0, pixelHeight: 0)
                                }
                            }
                        }
                        try await group.next() // o shell terminou ou o usuário fechou
                        group.cancelAll()
                    }
                }
                session.finish(error: nil)
            } catch {
                // Fechar um canal que o servidor já fechou (shell deu exit) não é erro para o usuário.
                let text = String(describing: error)
                session.finish(error: text.localizedCaseInsensitiveContains("already closed") || text.contains("alreadyClosed") ? nil : error)
            }
        }
        return session
    }

    public func close() async {
        try? await client.close()
        for p in parents.reversed() { try? await p.close() }
    }
}

/// Sessão interativa com PTY: bytes do servidor saem em `output`; teclado e resize entram por `send`/`resize`.
public final class ShellSession: @unchecked Sendable {
    enum Input: Sendable {
        case data(Data)
        case resize(Int, Int)
    }

    public let output: AsyncStream<Data>
    let inputs: AsyncStream<Input>
    private let outCont: AsyncStream<Data>.Continuation
    private let inCont: AsyncStream<Input>.Continuation
    private let lock = NSLock()
    private var _error: Error?

    init() {
        (output, outCont) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        (inputs, inCont) = AsyncStream.makeStream(of: Input.self)
    }

    public var error: Error? { lock.withLock { _error } }

    public func send(_ data: Data) { inCont.yield(.data(data)) }
    public func resize(cols: Int, rows: Int) { inCont.yield(.resize(cols, rows)) }
    public func close() { inCont.finish() }

    func emit(_ data: Data) { outCont.yield(data) }

    /// Sessão que só mostra um texto (previews e snapshots).
    public static func demo(text: String) -> ShellSession {
        let s = ShellSession()
        s.emit(Data(text.utf8))
        return s
    }

    func finish(error: Error?) {
        lock.withLock { _error = error }
        outCont.finish()
        inCont.finish()
    }
}

struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

extension Duration {
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}

/// Falha de autenticação (vale tentar a próxima credencial), em vez de rede ou chave do servidor.
func isAuthFailure(_ error: Error) -> Bool {
    let text = String(describing: error)
    return text.contains("allAuthenticationOptionsFailed") || text.contains("unsupportedPrivateKeyAuthentication")
        || text.contains("unsupportedPasswordAuthentication") || text.contains("Authentication")
}
