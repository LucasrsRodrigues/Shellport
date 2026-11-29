import Foundation
import Observation
import SSHKit

/// Arquivo remoto, exposto pelo Core para a interface não depender do SSHKit.
public typealias RemoteFile = SSHKit.RemoteFile

/// Uma transferência (envio, download ou sincronização da edição rápida) com progresso.
@MainActor
@Observable
public final class Transfer: Identifiable {
    public enum Direction: Sendable { case upload, download }
    public enum State: Equatable { case running, done, failed(String), cancelled }

    public let id = UUID()
    public let name: String
    public let direction: Direction
    public let total: UInt64?
    public internal(set) var done: UInt64 = 0
    public internal(set) var state: State = .running
    public let startedAt = Date()
    public internal(set) var finishedAt: Date?
    @ObservationIgnored var task: Task<Void, Never>?

    init(name: String, direction: Direction, total: UInt64?) {
        self.name = name; self.direction = direction; self.total = total
    }

    public var fraction: Double? {
        guard let total, total > 0 else { return state == .done ? 1 : nil }
        return min(1, Double(done) / Double(total))
    }

    /// Bytes por segundo desde o início.
    public var speed: Double {
        let elapsed = (finishedAt ?? Date()).timeIntervalSince(startedAt)
        return elapsed > 0 ? Double(done) / elapsed : 0
    }

    public func cancel() {
        task?.cancel()
        if state == .running { state = .cancelled; finishedAt = Date() }
    }
}

/// Painel SFTP de uma sessão (Figma 05): navega, envia, baixa e edita arquivos.
@MainActor
@Observable
public final class FileBrowser {
    public private(set) var path = ""
    public private(set) var entries: [RemoteFile] = []
    public private(set) var isLoading = false
    public var error: String?
    public var showHidden = false
    public private(set) var transfers: [Transfer] = []
    /// Arquivos abertos na edição rápida: caminho remoto → cópia local.
    public private(set) var editing: [String: URL] = [:]

    private var back: [String] = []
    @ObservationIgnored let fs: any RemoteFileSystem
    @ObservationIgnored private var watchers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let tempRoot: URL

    public init(fileSystem: any RemoteFileSystem, tempRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("Shellport Edits", isDirectory: true)) {
        self.fs = fileSystem
        self.tempRoot = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// Pastas primeiro, depois arquivos, em ordem natural; ocultos só se pedidos.
    public var visibleEntries: [RemoteFile] {
        entries
            .filter { showHidden || !$0.name.hasPrefix(".") }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    public var canGoBack: Bool { !back.isEmpty }

    // MARK: Navegação

    public func start() async {
        do {
            let home = try await fs.home()
            await load(home)
        } catch {
            self.error = "Não foi possível abrir o SFTP: \(error)"
        }
    }

    public func navigate(to newPath: String) async {
        if !path.isEmpty, newPath != path { back.append(path) }
        await load(newPath)
    }

    public func goBack() async {
        guard let previous = back.popLast() else { return }
        await load(previous)
    }

    public func goUp() async {
        await navigate(to: RemotePath.parent(path))
    }

    public func refresh() async { await load(path) }

    private func load(_ newPath: String) async {
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await fs.list(newPath)
            path = newPath
            error = nil
        } catch {
            self.error = "Não foi possível listar \(newPath): \(error)"
        }
    }

    // MARK: Envio (arrastar do Finder)

    /// Envia arquivos e pastas (recursivo) para o diretório atual.
    public func upload(_ urls: [URL]) {
        let destination = path
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                uploadDirectory(url, into: destination)
            } else {
                uploadFile(url, to: RemotePath.join(destination, url.lastPathComponent), refreshing: destination)
            }
        }
    }

    private func uploadFile(_ url: URL, to remote: String, refreshing dir: String?) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init)
        let transfer = Transfer(name: url.lastPathComponent, direction: .upload, total: size)
        transfers.append(transfer)
        let fs = fs
        transfer.task = Task { [weak self, weak transfer] in
            do {
                try await fs.upload(from: url, to: remote) { sent in
                    Task { @MainActor in transfer?.done = sent }
                }
                transfer?.finish(.done)
                if let dir, self?.path == dir { await self?.refresh() }
            } catch is CancellationError {
                transfer?.finish(.cancelled)
            } catch {
                transfer?.finish(.failed("\(error)"))
            }
        }
    }

    private func uploadDirectory(_ url: URL, into dir: String) {
        let remoteRoot = RemotePath.join(dir, url.lastPathComponent)
        let fs = fs
        Task { [weak self] in
            do {
                try? await fs.makeDirectory(remoteRoot) // já existir não é erro
                // O enumerator devolve caminhos com links resolvidos (/private/var…); compara com a base também resolvida.
                let base = url.resolvingSymlinksInPath().standardizedFileURL.path
                let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? []
                for item in items {
                    let full = item.resolvingSymlinksInPath().standardizedFileURL.path
                    guard full.hasPrefix(base + "/") else { continue }
                    let rel = String(full.dropFirst(base.count + 1))
                    let remote = RemotePath.join(remoteRoot, rel)
                    if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        try? await fs.makeDirectory(remote)
                    } else {
                        self?.uploadFile(item, to: remote, refreshing: nil)
                    }
                }
                if self?.path == dir { await self?.refresh() }
            }
        }
    }

    // MARK: Download

    public func download(_ file: RemoteFile, toDirectory dir: URL) {
        guard !file.isDirectory else {
            error = "Baixar pastas inteiras ainda não é suportado."
            return
        }
        let local = Self.uniqueURL(dir.appendingPathComponent(file.name))
        let transfer = Transfer(name: file.name, direction: .download, total: file.size)
        transfers.append(transfer)
        let fs = fs
        transfer.task = Task { [weak transfer] in
            do {
                try await fs.download(file.path, to: local) { got in
                    Task { @MainActor in transfer?.done = got }
                }
                transfer?.finish(.done)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: local)
                transfer?.finish(.cancelled)
            } catch {
                try? FileManager.default.removeItem(at: local)
                transfer?.finish(.failed("\(error)"))
            }
        }
    }

    // MARK: Edição rápida

    /// Baixa para uma pasta temporária, abre no editor padrão e reenvia a cada vez que o arquivo for salvo.
    public func edit(_ file: RemoteFile, open: @escaping @MainActor (URL) -> Void) {
        guard !file.isDirectory else { return }
        if let local = editing[file.path] { open(local); return }
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent(file.name)
        let fs = fs
        Task { [weak self] in
            do {
                try await fs.download(file.path, to: local) { _ in }
                guard let self else { return }
                self.editing[file.path] = local
                open(local)
                self.watch(local, remote: file.path)
            } catch {
                self?.error = "Não foi possível abrir \(file.name): \(error)"
            }
        }
    }

    /// Confere a data de modificação a cada segundo; mudou → envia de volta.
    private func watch(_ local: URL, remote: String) {
        let initial = Self.modificationDate(local)
        watchers[remote] = Task { [weak self] in
            var last = initial
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let now = Self.modificationDate(local)
                guard now != last, let self else { continue }
                last = now
                self.uploadFile(local, to: remote, refreshing: RemotePath.parent(remote))
            }
        }
    }

    public func stopEditing(_ remote: String) {
        watchers[remote]?.cancel()
        watchers[remote] = nil
        if let local = editing.removeValue(forKey: remote) { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
    }

    // MARK: Pastas e arquivos

    public func makeDirectory(named name: String) async {
        guard Self.isValidName(name) else { error = "Nome inválido."; return }
        do { try await fs.makeDirectory(RemotePath.join(path, name)); await refresh() }
        catch { self.error = "Não foi possível criar a pasta: \(error)" }
    }

    public func rename(_ file: RemoteFile, to name: String) async {
        guard Self.isValidName(name), name != file.name else { return }
        do { try await fs.rename(file.path, to: RemotePath.join(RemotePath.parent(file.path), name)); await refresh() }
        catch { self.error = "Não foi possível renomear: \(error)" }
    }

    public func delete(_ file: RemoteFile) async {
        do { try await fs.remove(file.path, isDirectory: file.isDirectory); await refresh() }
        catch { self.error = file.isDirectory ? "Não foi possível apagar a pasta (precisa estar vazia): \(error)" : "Não foi possível apagar: \(error)" }
    }

    public func clearFinishedTransfers() {
        transfers.removeAll { $0.state != .running }
    }

    public func close() async {
        for (remote, _) in watchers { stopEditing(remote) }
        for t in transfers { t.cancel() }
        await fs.close()
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: Utilidades

    static func isValidName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && !n.contains("/") && n != "." && n != ".."
    }

    nonisolated static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// "arquivo.txt" → "arquivo 2.txt" se já existir (como o Finder).
    static func uniqueURL(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}

extension Transfer {
    func finish(_ s: State) {
        guard state == .running else { return }
        state = s
        finishedAt = Date()
        if s == .done, let total { done = total }
    }
}
