import Foundation
import NIO
import NIOSSH

// Cliente do protocolo ssh-agent (draft-miller-ssh-agent): lista identidades e pede assinaturas.
// Funciona com o ssh-agent do OpenSSH/macOS, 1Password, Secretive e similares via SSH_AUTH_SOCK.
//
// Limitação conhecida: a API de assinatura do NIOSSH é síncrona, então a chamada ao agent bloqueia
// a thread do event loop até o agent responder. Se o agent pedir confirmação (Touch ID no 1Password
// ou Secretive), esse event loop fica parado durante a confirmação. Ver FORK.md.

public struct SSHAgentIdentity: Sendable, Hashable {
    /// Blob da chave pública no formato SSH (string tipo + campos).
    public let blob: Data
    public let comment: String
    public let keyType: String

    /// Linha no formato authorized_keys.
    public var openSSHPublicKey: String { "\(keyType) \(blob.base64EncodedString()) \(comment)" }
}

public enum SSHAgentError: Error, CustomStringConvertible {
    case noSocket
    case connect(String, errno: Int32)
    case io(errno: Int32)
    case agentFailure
    case malformedResponse
    case unexpectedSignatureType(expected: String, got: String)

    public var description: String {
        switch self {
        case .noSocket: return "SSH_AUTH_SOCK não está definido"
        case .connect(let p, let e): return "não foi possível conectar ao agent em \(p) (\(String(cString: strerror(e))))"
        case .io(let e): return "erro de comunicação com o agent (\(String(cString: strerror(e))))"
        case .agentFailure: return "o agent recusou o pedido"
        case .malformedResponse: return "resposta inválida do agent"
        case .unexpectedSignatureType(let e, let g): return "o agent assinou com \(g), esperado \(e)"
        }
    }
}

public final class SSHAgentClient: @unchecked Sendable {
    public let socketPath: String
    private let lock = NSLock()

    static let requestIdentities: UInt8 = 11
    static let identitiesAnswer: UInt8 = 12
    static let signRequest: UInt8 = 13
    static let signResponse: UInt8 = 14
    static let failure: UInt8 = 5
    public static let flagRSASHA256: UInt32 = 2
    public static let flagRSASHA512: UInt32 = 4

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    /// Agent do ambiente (SSH_AUTH_SOCK), se houver.
    public static func fromEnvironment() -> SSHAgentClient? {
        guard let path = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], !path.isEmpty else { return nil }
        return SSHAgentClient(socketPath: path)
    }

    public func identities() throws -> [SSHAgentIdentity] {
        var reply = try roundTrip([Self.requestIdentities])
        guard reply.readInteger(as: UInt8.self) == Self.identitiesAnswer, let n = reply.readInteger(as: UInt32.self) else {
            throw SSHAgentError.malformedResponse
        }
        var out: [SSHAgentIdentity] = []
        for _ in 0..<n {
            guard var blob = reply.readSSHBuffer(), let commentBuf = reply.readSSHBuffer() else { throw SSHAgentError.malformedResponse }
            let full = blob.getData(at: blob.readerIndex, length: blob.readableBytes) ?? Data()
            guard let typeBuf = blob.readSSHBuffer() else { continue }
            out.append(SSHAgentIdentity(
                blob: full,
                comment: commentBuf.getString(at: commentBuf.readerIndex, length: commentBuf.readableBytes) ?? "",
                keyType: typeBuf.getString(at: typeBuf.readerIndex, length: typeBuf.readableBytes) ?? ""
            ))
        }
        return out
    }

    /// Pede ao agent para assinar `data` com a chave `blob`. Devolve (tipo da assinatura, bytes).
    public func sign(blob: Data, data: Data, flags: UInt32) throws -> (type: String, signature: Data) {
        var req = ByteBuffer()
        req.writeInteger(Self.signRequest)
        req.writeSSHString(blob)
        req.writeSSHString(data)
        req.writeInteger(flags)
        var reply = try roundTrip(Array(req.readableBytesView))
        guard let kind = reply.readInteger(as: UInt8.self) else { throw SSHAgentError.malformedResponse }
        if kind == Self.failure { throw SSHAgentError.agentFailure }
        guard kind == Self.signResponse, var sig = reply.readSSHBuffer(),
              let typeBuf = sig.readSSHBuffer(), let body = sig.readSSHBuffer() else {
            throw SSHAgentError.malformedResponse
        }
        let type = typeBuf.getString(at: typeBuf.readerIndex, length: typeBuf.readableBytes) ?? ""
        return (type, body.getData(at: body.readerIndex, length: body.readableBytes) ?? Data())
    }

    // MARK: - Socket (bloqueante, uma conexão por pedido)

    private func roundTrip(_ payload: [UInt8]) throws -> ByteBuffer {
        try lock.withLock {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw SSHAgentError.io(errno: errno) }
            defer { close(fd) }

            var timeout = timeval(tv_sec: 120, tv_usec: 0) // dá tempo para confirmação com Touch ID
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(socketPath.utf8)
            guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw SSHAgentError.connect(socketPath, errno: ENAMETOOLONG) }
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: pathBytes)
                raw[pathBytes.count] = 0
            }
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard rc == 0 else { throw SSHAgentError.connect(socketPath, errno: errno) }

            var frame = [UInt8]()
            let len = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: len) { frame.append(contentsOf: $0) }
            frame.append(contentsOf: payload)
            try writeAll(fd, frame)

            let header = try readExactly(fd, 4)
            let n = header.reduce(0) { ($0 << 8) | Int($1) }
            guard n > 0, n < 256 * 1024 else { throw SSHAgentError.malformedResponse }
            return ByteBuffer(bytes: try readExactly(fd, n))
        }
    }

    private func writeAll(_ fd: Int32, _ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let r = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if r < 0 { if errno == EINTR { continue }; throw SSHAgentError.io(errno: errno) }
            sent += r
        }
    }

    private func readExactly(_ fd: Int32, _ n: Int) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = buf[got...].withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if r < 0 { if errno == EINTR { continue }; throw SSHAgentError.io(errno: errno) }
            if r == 0 { throw SSHAgentError.malformedResponse }
            got += r
        }
        return buf
    }
}
