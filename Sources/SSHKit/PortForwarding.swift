@preconcurrency import Citadel
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

// Túneis (onda 8): -L local, -R remoto e -D dinâmico (SOCKS5).
// Cada conexão aceita vira um canal SSH próprio, e os dois lados são emendados
// com meio-fechamento (EOF de um lado chega ao outro sem derrubar a resposta).

public enum ForwardKind: String, Sendable, CaseIterable, Codable {
    /// -L: porta no Mac → destino visto pelo servidor.
    case local
    /// -R: porta no servidor → destino visto pelo Mac.
    case remote
    /// -D: proxy SOCKS5 no Mac; o destino vem de cada pedido.
    case dynamic
}

public struct ForwardSpec: Sendable, Equatable {
    public var kind: ForwardKind
    /// Onde escutar: no Mac (local/dinâmico) ou no servidor (remoto).
    public var listenHost: String
    public var listenPort: Int
    /// Destino (ignorado no dinâmico).
    public var targetHost: String
    public var targetPort: Int

    public init(kind: ForwardKind, listenHost: String, listenPort: Int, targetHost: String = "", targetPort: Int = 0) {
        self.kind = kind; self.listenHost = listenHost; self.listenPort = listenPort
        self.targetHost = targetHost; self.targetPort = targetPort
    }
}

public enum ForwardEvent: Sendable, Equatable {
    case opened
    case closed
    /// Uma conexão não pôde ser aberta (o túnel continua de pé).
    case failed(String)
}

public protocol ActiveForward: AnyObject, Sendable {
    /// Porta realmente em uso (útil quando se pede a 0).
    var boundPort: Int { get }
    func stop() async
}

public enum ForwardError: Error, CustomStringConvertible, Equatable {
    case unsupported
    case portInUse(Int)
    case remoteRefused(String)

    public var description: String {
        switch self {
        case .unsupported: "esta conexão não suporta túneis"
        case .portInUse(let p): "a porta \(p) já está em uso no Mac"
        case .remoteRefused(let why): "o servidor recusou o túnel: \(why)"
        }
    }
}

extension SSHTransport {
    public func forward(_ spec: ForwardSpec, onEvent: @escaping @Sendable (ForwardEvent) -> Void) async throws -> any ActiveForward {
        throw ForwardError.unsupported
    }
    public func onDisconnect(_ handler: @escaping @Sendable () -> Void) {}
}

// MARK: - Citadel

typealias ByteChannel = NIOAsyncChannel<ByteBuffer, ByteBuffer>
private let halfClose = ByteChannel.Configuration(isOutboundHalfClosureEnabled: true)

extension CitadelTransport {
    public func forward(_ spec: ForwardSpec, onEvent: @escaping @Sendable (ForwardEvent) -> Void) async throws -> any ActiveForward {
        switch spec.kind {
        case .local:
            return try await ListeningForward.start(host: spec.listenHost, port: spec.listenPort) { [client] conn in
                await Self.serveLocal(conn, client: client, target: (spec.targetHost, spec.targetPort), onEvent: onEvent)
            }
        case .dynamic:
            return try await ListeningForward.start(host: spec.listenHost, port: spec.listenPort) { [client] conn in
                await Self.serveSOCKS(conn, client: client, onEvent: onEvent)
            }
        case .remote:
            return try await RemoteForward.start(client: client, spec: spec, onEvent: onEvent)
        }
    }

    public func onDisconnect(_ handler: @escaping @Sendable () -> Void) {
        client.onDisconnect(perform: handler)
    }

    static func openDirect(_ client: SSHClient, host: String, port: Int, origin: SocketAddress?) async throws -> ByteChannel {
        let box = Locked<ByteChannel?>(nil)
        let origin = try origin ?? SocketAddress(ipAddress: "127.0.0.1", port: 0)
        _ = try await client.createDirectTCPIPChannel(
            using: SSHChannelType.DirectTCPIP(targetHost: host, targetPort: port, originatorAddress: origin)
        ) { ch in
            ch.eventLoop.makeCompletedFuture {
                box.set(try ByteChannel(wrappingChannelSynchronously: ch, configuration: halfClose))
            }
        }
        guard let ch = box.get() else { throw ForwardError.unsupported }
        return ch
    }

    static func serveLocal(_ conn: ByteChannel, client: SSHClient, target: (String, Int), onEvent: @Sendable (ForwardEvent) -> Void) async {
        let remote: ByteChannel
        do {
            remote = try await openDirect(client, host: target.0, port: target.1, origin: conn.channel.remoteAddress)
        } catch {
            onEvent(.failed("não abriu \(target.0):\(target.1) pelo servidor"))
            try? await conn.channel.close()
            return
        }
        onEvent(.opened)
        defer { onEvent(.closed) }
        try? await conn.executeThenClose { ci, co in
            var it = ci.makeAsyncIterator()
            try await remote.executeThenClose { ri, ro in
                await splice(&it, co, ri, ro, pending: [])
            }
        }
    }

    static func serveSOCKS(_ conn: ByteChannel, client: SSHClient, onEvent: @Sendable (ForwardEvent) -> Void) async {
        try? await conn.executeThenClose { ci, co in
            var it = ci.makeAsyncIterator()
            var buf: [UInt8] = []
            func more() async throws -> Bool {
                guard let b = try await it.next() else { return false }
                buf += b.readableBytesView
                return true
            }
            // 1. Saudação: só "sem autenticação" (o proxy escuta no Mac).
            var greeting: SOCKS5.Greeting
            while true {
                greeting = SOCKS5.parseGreeting(buf)
                if case .needMore = greeting { guard try await more() else { return } } else { break }
            }
            guard case .ok(let used, let noAuth) = greeting else { return }
            buf.removeFirst(used)
            try await co.write(ByteBuffer(bytes: [5, noAuth ? 0x00 : 0xFF]))
            guard noAuth else { return }
            // 2. Pedido CONNECT.
            var request: SOCKS5.Request
            while true {
                request = SOCKS5.parseRequest(buf)
                if case .needMore = request { guard try await more() else { return } } else { break }
            }
            switch request {
            case .needMore, .invalid:
                return
            case .unsupported(let code):
                try await co.write(ByteBuffer(bytes: SOCKS5.reply(code)))
                return
            case .connect(let host, let port, let used):
                buf.removeFirst(used)
                let remote: ByteChannel
                do {
                    remote = try await openDirect(client, host: host, port: port, origin: conn.channel.remoteAddress)
                } catch {
                    onEvent(.failed("não abriu \(host):\(port) pelo servidor"))
                    try await co.write(ByteBuffer(bytes: SOCKS5.reply(SOCKS5.connectionRefused)))
                    return
                }
                try await co.write(ByteBuffer(bytes: SOCKS5.reply(0)))
                onEvent(.opened)
                defer { onEvent(.closed) }
                try await remote.executeThenClose { ri, ro in
                    await splice(&it, co, ri, ro, pending: buf)
                }
            }
        }
    }
}

/// Emenda os dois lados até ambos fecharem. `it` é o lado aceito (cliente), `ri/ro` o outro.
func splice(_ it: inout NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator,
            _ co: NIOAsyncChannelOutboundWriter<ByteBuffer>,
            _ ri: NIOAsyncChannelInboundStream<ByteBuffer>,
            _ ro: NIOAsyncChannelOutboundWriter<ByteBuffer>,
            pending: [UInt8]) async {
    await withTaskGroup(of: Void.self) { group in
        group.addTask {
            do { for try await d in ri { try await co.write(d) } } catch {}
            co.finish()
        }
        do {
            if !pending.isEmpty { try await ro.write(ByteBuffer(bytes: pending)) }
            while let d = try await it.next() { try await ro.write(d) }
        } catch {}
        ro.finish()
        await group.waitForAll()
    }
}

// MARK: - Escuta no Mac (-L e -D)

final class ListeningForward: ActiveForward, @unchecked Sendable {
    let boundPort: Int
    private let server: Channel
    private let tracker = ChannelTracker()
    private var task: Task<Void, Never>?

    private init(boundPort: Int, server: Channel) { self.boundPort = boundPort; self.server = server }

    static func start(host: String, port: Int, handle: @escaping @Sendable (ByteChannel) async -> Void) async throws -> ListeningForward {
        let server: NIOAsyncChannel<ByteChannel, Never>
        do {
            server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                .bind(host: host, port: port) { ch in
                    ch.eventLoop.makeCompletedFuture { try ByteChannel(wrappingChannelSynchronously: ch, configuration: halfClose) }
                }
        } catch let e as IOError where e.errnoCode == EADDRINUSE {
            throw ForwardError.portInUse(port)
        }
        let fwd = ListeningForward(boundPort: server.channel.localAddress?.port ?? port, server: server.channel)
        let tracker = fwd.tracker
        fwd.task = Task {
            try? await server.executeThenClose { inbound in
                await withDiscardingTaskGroup { group in
                    do {
                        for try await conn in inbound {
                            tracker.add(conn.channel)
                            group.addTask {
                                await handle(conn)
                                tracker.remove(conn.channel)
                            }
                        }
                    } catch {}
                }
            }
        }
        return fwd
    }

    func stop() async {
        task?.cancel()
        try? await server.close()
        tracker.closeAll()
    }
}

// MARK: - Escuta no servidor (-R)

final class RemoteForward: ActiveForward, @unchecked Sendable {
    let boundPort: Int
    private let task: Task<Void, Never>
    private let tracker: ChannelTracker

    private init(boundPort: Int, task: Task<Void, Never>, tracker: ChannelTracker) {
        self.boundPort = boundPort; self.task = task; self.tracker = tracker
    }

    static func start(client: SSHClient, spec: ForwardSpec, onEvent: @escaping @Sendable (ForwardEvent) -> Void) async throws -> RemoteForward {
        let tracker = ChannelTracker()
        let (ready, readyCont) = AsyncThrowingStream<Int, Error>.makeStream()
        let (incoming, incomingCont) = AsyncStream<ByteChannel>.makeStream()
        let target = (spec.targetHost, spec.targetPort)
        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    do {
                        try await client.withRemotePortForward(
                            host: spec.listenHost, port: spec.listenPort,
                            onOpen: { f in readyCont.yield(f.boundPort) }
                        ) { ch, _ in
                            ch.eventLoop.makeCompletedFuture {
                                try ch.pipeline.syncOperations.addHandler(SSHDataToBuffer())
                                incomingCont.yield(try ByteChannel(wrappingChannelSynchronously: ch, configuration: halfClose))
                            }
                        }
                        readyCont.finish()
                    } catch {
                        readyCont.finish(throwing: error)
                    }
                    incomingCont.finish()
                }
                group.addTask {
                    await withDiscardingTaskGroup { conns in
                        for await conn in incoming {
                            tracker.add(conn.channel)
                            conns.addTask {
                                await serveRemote(conn, target: target, onEvent: onEvent)
                                tracker.remove(conn.channel)
                            }
                        }
                    }
                }
            }
        }
        do {
            for try await port in ready { return RemoteForward(boundPort: port, task: task, tracker: tracker) }
            throw ForwardError.remoteRefused("sem resposta")
        } catch let e as ForwardError {
            task.cancel(); throw e
        } catch {
            task.cancel()
            throw ForwardError.remoteRefused("AllowTcpForwarding desligado ou porta \(spec.listenPort) ocupada no servidor")
        }
    }

    static func serveRemote(_ conn: ByteChannel, target: (String, Int), onEvent: @Sendable (ForwardEvent) -> Void) async {
        let local: ByteChannel
        do {
            local = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .channelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                .connect(host: target.0, port: target.1) { ch in
                    ch.eventLoop.makeCompletedFuture { try ByteChannel(wrappingChannelSynchronously: ch, configuration: halfClose) }
                }
        } catch {
            onEvent(.failed("nada respondendo em \(target.0):\(target.1) no Mac"))
            try? await conn.channel.close()
            return
        }
        onEvent(.opened)
        defer { onEvent(.closed) }
        try? await conn.executeThenClose { ci, co in
            var it = ci.makeAsyncIterator()
            try await local.executeThenClose { li, lo in
                await splice(&it, co, li, lo, pending: [])
            }
        }
    }

    func stop() async {
        task.cancel()
        tracker.closeAll()
    }
}

// MARK: - SOCKS5 (RFC 1928, só CONNECT sem autenticação)

public enum SOCKS5 {
    public enum Greeting: Equatable { case needMore, ok(consumed: Int, noAuth: Bool), invalid }
    public enum Request: Equatable {
        case needMore
        case connect(host: String, port: Int, consumed: Int)
        /// Pedido válido mas não atendido: responder com este código.
        case unsupported(UInt8)
        case invalid
    }

    public static let connectionRefused: UInt8 = 0x05
    public static let commandNotSupported: UInt8 = 0x07
    public static let addressNotSupported: UInt8 = 0x08

    public static func parseGreeting(_ b: [UInt8]) -> Greeting {
        guard b.count >= 2 else { return .needMore }
        guard b[0] == 5 else { return .invalid }
        let n = Int(b[1])
        guard b.count >= 2 + n else { return .needMore }
        return .ok(consumed: 2 + n, noAuth: b[2..<(2 + n)].contains(0))
    }

    public static func parseRequest(_ b: [UInt8]) -> Request {
        guard b.count >= 4 else { return .needMore }
        guard b[0] == 5, b[2] == 0 else { return .invalid }
        let host: String
        let start: Int
        switch b[3] {
        case 1:
            guard b.count >= 10 else { return .needMore }
            host = b[4..<8].map(String.init).joined(separator: ".")
            start = 8
        case 3:
            guard b.count >= 5 else { return .needMore }
            let len = Int(b[4])
            guard b.count >= 5 + len + 2 else { return .needMore }
            host = String(decoding: b[5..<(5 + len)], as: UTF8.self)
            start = 5 + len
        case 4:
            guard b.count >= 22 else { return .needMore }
            host = stride(from: 4, to: 20, by: 2).map { String(format: "%x", Int(b[$0]) << 8 | Int(b[$0 + 1])) }.joined(separator: ":")
            start = 20
        default:
            return .unsupported(addressNotSupported)
        }
        guard b[1] == 1 else { return .unsupported(commandNotSupported) }
        let port = Int(b[start]) << 8 | Int(b[start + 1])
        return .connect(host: host, port: port, consumed: start + 2)
    }

    /// Resposta com endereço 0.0.0.0:0 (o cliente não usa).
    public static func reply(_ code: UInt8) -> [UInt8] { [5, code, 0, 1, 0, 0, 0, 0, 0, 0] }
}

// MARK: - Apoio

/// Converte os dados do canal SSH em bytes simples (o Citadel não faz isso no -R).
final class SSHDataToBuffer: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { context.fireErrorCaught($0) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard case .channel = d.type, case .byteBuffer(let bytes) = d.data else { return } // stderr não existe em tcpip
        context.fireChannelRead(wrapInboundOut(bytes))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
}

/// Conexões abertas de um túnel, para fechar todas ao desligar.
final class ChannelTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var open: [ObjectIdentifier: Channel] = [:]
    func add(_ c: Channel) { lock.withLock { open[ObjectIdentifier(c)] = c } }
    func remove(_ c: Channel) { lock.withLock { open[ObjectIdentifier(c)] = nil } }
    func closeAll() {
        let all = lock.withLock { Array(open.values) }
        for c in all { c.close(promise: nil) }
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
}
