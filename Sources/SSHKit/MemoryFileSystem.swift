import Foundation

/// Sistema de arquivos remoto em memória (testes, previews e snapshots).
public final class MemoryFileSystem: RemoteFileSystem, @unchecked Sendable {
    private var files: [String: Data] = [:]
    private var dirs: Set<String> = ["/"]
    private var mtimes: [String: Date] = [:]
    private let lock = NSLock()
    public let homePath: String

    public init(home: String = "/home/deploy") {
        homePath = home
        var p = home
        while p != "/" { dirs.insert(p); p = RemotePath.parent(p) }
    }

    public func addFile(_ path: String, _ data: Data, modified: Date = Date()) {
        lock.withLock {
            files[path] = data
            mtimes[path] = modified
            var p = RemotePath.parent(path)
            while p != "/" { dirs.insert(p); p = RemotePath.parent(p) }
        }
    }

    public func addDirectory(_ path: String) { lock.withLock { _ = dirs.insert(path) } }

    public func contents(_ path: String) -> Data? { lock.withLock { files[path] } }

    public func home() async throws -> String { homePath }

    public func list(_ path: String) async throws -> [RemoteFile] {
        try lock.withLock {
            guard dirs.contains(path) else { throw CocoaError(.fileNoSuchFile) }
            let childDirs = dirs.filter { $0 != path && RemotePath.parent($0) == path }
                .map { RemoteFile(name: ($0 as NSString).lastPathComponent, path: $0, size: nil, modified: mtimes[$0], isDirectory: true) }
            let childFiles = files.filter { RemotePath.parent($0.key) == path }
                .map { RemoteFile(name: ($0.key as NSString).lastPathComponent, path: $0.key, size: UInt64($0.value.count), modified: mtimes[$0.key], isDirectory: false) }
            return childDirs + childFiles
        }
    }

    public func upload(from local: URL, to remotePath: String, progress: @escaping @Sendable (UInt64) -> Void) async throws {
        let data = try Data(contentsOf: local)
        addFile(remotePath, data)
        progress(UInt64(data.count))
    }

    public func download(_ remotePath: String, to local: URL, progress: @escaping @Sendable (UInt64) -> Void) async throws {
        guard let data = contents(remotePath) else { throw CocoaError(.fileNoSuchFile) }
        try data.write(to: local)
        progress(UInt64(data.count))
    }

    public func makeDirectory(_ path: String) async throws { addDirectory(path) }

    public func remove(_ path: String, isDirectory: Bool) async throws {
        try lock.withLock {
            if isDirectory {
                guard !files.keys.contains(where: { $0.hasPrefix(path + "/") }) else { throw CocoaError(.fileWriteNoPermission) }
                dirs.remove(path)
            } else {
                files[path] = nil
            }
        }
    }

    public func rename(_ from: String, to: String) async throws {
        lock.withLock {
            if let d = files.removeValue(forKey: from) { files[to] = d; mtimes[to] = Date() }
            else if dirs.remove(from) != nil { dirs.insert(to) }
        }
    }

    public func close() async {}

    /// Exemplo igual à tela 05 do Figma.
    public static func demo() -> MemoryFileSystem {
        let fs = MemoryFileSystem(home: "/srv/api")
        let now = Date()
        for d in ["config", "releases", "logs", "scripts"] { fs.addDirectory("/srv/api/\(d)") }
        fs.addFile("/srv/api/docker-compose.yml", Data(count: 2_450), modified: now.addingTimeInterval(-3_000))
        fs.addFile("/srv/api/.env.production", Data(count: 1_100), modified: now.addingTimeInterval(-25 * 86_400))
        fs.addFile("/srv/api/Makefile", Data(count: 860), modified: now.addingTimeInterval(-39 * 86_400))
        fs.addFile("/srv/api/README.md", Data(count: 6_200), modified: now.addingTimeInterval(-39 * 86_400))
        fs.addFile("/srv/api/backup-2026-11-27.sql.gz", Data(count: 1_000), modified: now.addingTimeInterval(-86_400))
        return fs
    }
}
