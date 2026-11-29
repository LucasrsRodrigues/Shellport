@preconcurrency import Citadel
import Foundation
import NIOCore

/// Um arquivo ou diretório remoto (linha do painel SFTP).
public struct RemoteFile: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let size: UInt64?
    public let modified: Date?
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let permissions: UInt32?

    public init(name: String, path: String, size: UInt64?, modified: Date?, isDirectory: Bool, isSymlink: Bool = false, permissions: UInt32? = nil) {
        self.name = name; self.path = path; self.size = size; self.modified = modified
        self.isDirectory = isDirectory; self.isSymlink = isSymlink; self.permissions = permissions
    }
}

/// Sistema de arquivos remoto (SFTP). Uma conexão SFTP aberta e reaproveitada pelo painel.
public protocol RemoteFileSystem: AnyObject, Sendable {
    /// Caminho absoluto do diretório inicial (home do usuário).
    func home() async throws -> String
    func list(_ path: String) async throws -> [RemoteFile]
    /// Envia um arquivo local; `progress` recebe o total enviado até agora.
    func upload(from local: URL, to remotePath: String, progress: @escaping @Sendable (UInt64) -> Void) async throws
    /// Baixa para um arquivo local; `progress` recebe o total baixado até agora.
    func download(_ remotePath: String, to local: URL, progress: @escaping @Sendable (UInt64) -> Void) async throws
    func makeDirectory(_ path: String) async throws
    func remove(_ path: String, isDirectory: Bool) async throws
    func rename(_ from: String, to: String) async throws
    func close() async
}

public enum RemotePath {
    public static func join(_ dir: String, _ name: String) -> String {
        dir == "/" ? "/" + name : (dir.hasSuffix("/") ? dir + name : dir + "/" + name)
    }

    public static func parent(_ path: String) -> String {
        guard path != "/" else { return "/" }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let i = trimmed.lastIndex(of: "/") else { return "/" }
        return i == trimmed.startIndex ? "/" : String(trimmed[..<i])
    }

    /// Componentes para o breadcrumb: "/srv/api" → ["/", "srv", "api"].
    public static func components(_ path: String) -> [(name: String, path: String)] {
        var out: [(String, String)] = [("/", "/")]
        var current = ""
        for part in path.split(separator: "/") {
            current += "/" + part
            out.append((String(part), current))
        }
        return out
    }
}

/// SFTP via Citadel, com um único canal SFTP para a vida do painel.
final class CitadelFileSystem: RemoteFileSystem, @unchecked Sendable {
    let sftp: SFTPClient
    /// 128 KB por pedido: abaixo do limite de 256 KB do sftp-server do OpenSSH.
    static let chunk = 128 * 1024

    init(sftp: SFTPClient) {
        self.sftp = sftp
    }

    func home() async throws -> String {
        try await sftp.getRealPath(atPath: ".")
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        let names = try await sftp.listDirectory(atPath: path)
        return names.flatMap(\.components)
            .filter { $0.filename != "." && $0.filename != ".." }
            .map { c in
                let perms = c.attributes.permissions
                let type = perms.map { $0 & 0o170000 }
                return RemoteFile(
                    name: c.filename,
                    path: RemotePath.join(path, c.filename),
                    size: c.attributes.size,
                    modified: c.attributes.accessModificationTime?.modificationTime,
                    // Sem permissões (raro), usa o "d" do longname estilo ls -l.
                    isDirectory: type.map { $0 == 0o040000 } ?? c.longname.hasPrefix("d"),
                    isSymlink: type.map { $0 == 0o120000 } ?? c.longname.hasPrefix("l"),
                    permissions: perms.map { $0 & 0o7777 }
                )
            }
    }

    func upload(from local: URL, to remotePath: String, progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        let file = try await sftp.openFile(filePath: remotePath, flags: [.write, .create, .truncate])
        do {
            var offset: UInt64 = 0
            while let data = try handle.read(upToCount: Self.chunk), !data.isEmpty {
                try Task.checkCancellation()
                try await file.write(ByteBuffer(bytes: data), at: offset)
                offset += UInt64(data.count)
                progress(offset)
            }
            try await file.close()
        } catch {
            try? await file.close()
            throw error
        }
    }

    func download(_ remotePath: String, to local: URL, progress: @escaping @Sendable (UInt64) -> Void) async throws {
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let out = try FileHandle(forWritingTo: local)
        defer { try? out.close() }
        let file = try await sftp.openFile(filePath: remotePath, flags: .read)
        do {
            let size = try await file.readAttributes().size
            var offset: UInt64 = 0
            while size.map({ offset < $0 }) ?? true {
                try Task.checkCancellation()
                let buffer = try await file.read(from: offset, length: UInt32(Self.chunk))
                if buffer.readableBytes == 0 { break }
                try out.write(contentsOf: Data(buffer.readableBytesView))
                offset += UInt64(buffer.readableBytes)
                progress(offset)
            }
            try await file.close()
        } catch {
            try? await file.close()
            throw error
        }
    }

    func makeDirectory(_ path: String) async throws {
        try await sftp.createDirectory(atPath: path)
    }

    func remove(_ path: String, isDirectory: Bool) async throws {
        if isDirectory { try await sftp.rmdir(at: path) } else { try await sftp.remove(at: path) }
    }

    func rename(_ from: String, to: String) async throws {
        try await sftp.rename(at: from, to: to)
    }

    func close() async {
        try? await sftp.close()
    }
}

extension CitadelTransport {
    public func openFileSystem() async throws -> any RemoteFileSystem {
        CitadelFileSystem(sftp: try await client.openSFTP())
    }
}
