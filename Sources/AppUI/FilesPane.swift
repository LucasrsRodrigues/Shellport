import AppKit
import Core
import DesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Painel SFTP ao lado do terminal (Figma 05).
struct FilesPane: View {
    let session: Session
    let onClose: () -> Void
    @State private var browser: FileBrowser?
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let browser {
                FilesBrowserView(browser: browser, onClose: onClose)
            } else if loadFailed {
                ContentUnavailableView("SFTP indisponível", systemImage: "folder.badge.questionmark",
                                       description: Text("O servidor não aceitou abrir o subsistema SFTP."))
            } else {
                ProgressView("Abrindo SFTP…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DS.Background.window)
        .task(id: session.id) {
            browser = session.files
            if browser == nil {
                browser = await session.openFiles()
                loadFailed = browser == nil
            }
        }
    }
}

private struct FilesBrowserView: View {
    @Bindable var browser: FileBrowser
    let onClose: () -> Void
    @State private var selection: Set<String> = []
    @State private var dropTargeted = false
    @State private var renaming: RemoteFile?
    @State private var newName = ""
    @State private var creatingFolder = false
    @State private var confirmDelete: RemoteFile?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            list
                .overlay { if dropTargeted { dropHint } }
                .dropDestination(for: URL.self) { urls, _ in
                    browser.upload(urls)
                    return true
                } isTargeted: { dropTargeted = $0 }
            if let error = browser.error {
                Text(error).font(.callout).foregroundStyle(DS.Status.offline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
                    .onTapGesture { browser.error = nil }
            }
            TransfersView(browser: browser)
        }
        .alert("Renomear", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $newName)
            Button("Renomear") { if let f = renaming { Task { await browser.rename(f, to: newName) } }; renaming = nil }
            Button("Cancelar", role: .cancel) { renaming = nil }
        }
        .alert("Nova pasta", isPresented: $creatingFolder) {
            TextField("Nome", text: $newName)
            Button("Criar") { let n = newName; Task { await browser.makeDirectory(named: n) } }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog("Apagar \(confirmDelete?.name ?? "")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Apagar no servidor", role: .destructive) { if let f = confirmDelete { Task { await browser.delete(f) } }; confirmDelete = nil }
        } message: {
            Text("Isso apaga o arquivo no servidor e não pode ser desfeito.")
        }
    }

    // MARK: Cabeçalho com breadcrumb

    private var header: some View {
        HStack(spacing: DS.Space.xs) {
            Button { Task { await browser.goBack() } } label: { Image(systemName: "chevron.left") }
                .disabled(!browser.canGoBack).help("Voltar")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.xs) {
                    ForEach(Array(RemotePathComponents.of(browser.path).enumerated()), id: \.offset) { i, c in
                        if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(DS.Label.tertiary) }
                        Button { Task { await browser.navigate(to: c.path) } } label: {
                            Label(c.name, systemImage: "folder")
                                .labelStyle(.titleAndIcon)
                                .foregroundStyle(c.path == browser.path ? DS.Label.primary : DS.Label.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.callout)
                .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.xs)
            }
            .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.sm))
            if browser.isLoading { ProgressView().controlSize(.small) }
            Button { Task { await browser.refresh() } } label: { Image(systemName: "arrow.clockwise") }.help("Atualizar")
            Button(action: chooseUpload) { Image(systemName: "square.and.arrow.up") }.help("Enviar arquivos…")
            Button { newName = ""; creatingFolder = true } label: { Image(systemName: "folder.badge.plus") }.help("Nova pasta")
            Menu {
                Toggle("Mostrar ocultos", isOn: $browser.showHidden)
                Button("Copiar caminho") { copy(browser.path) }
            } label: { Image(systemName: "ellipsis") }
            .menuIndicator(.hidden)
            .fixedSize()
            Button(action: onClose) { Image(systemName: "xmark") }.help("Fechar painel (⇧⌘F)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10).padding(.vertical, DS.Space.m)
    }

    // MARK: Lista

    private var list: some View {
        Table(browser.visibleEntries, selection: $selection) {
            TableColumn("Nome") { f in
                Label {
                    Text(f.name).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: f.isDirectory ? "folder.fill" : (f.isSymlink ? "arrow.turn.up.right" : "doc"))
                        .foregroundStyle(f.isDirectory ? AnyShapeStyle(DS.accent) : AnyShapeStyle(DS.Label.secondary))
                }
            }
            TableColumn("Tamanho") { f in
                Text(f.isDirectory ? "—" : f.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                    .foregroundStyle(DS.Label.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(72)
            TableColumn("Modificado") { f in
                Text(f.modified.map { $0.formatted(.relative(presentation: .named)) } ?? "").foregroundStyle(DS.Label.secondary)
            }
            .width(min: 90, ideal: 110)
        }
        .contextMenu(forSelectionType: String.self) { paths in
            if let f = browser.visibleEntries.first(where: { paths.contains($0.path) }) {
                if f.isDirectory {
                    Button("Abrir") { Task { await browser.navigate(to: f.path) } }
                } else {
                    Button("Abrir no editor") { edit(f) }
                    Button("Baixar para Downloads") { browser.download(f, toDirectory: .downloadsDirectory) }
                    Button("Baixar…") { chooseDownload(f) }
                }
                Divider()
                Button("Renomear…") { newName = f.name; renaming = f }
                Button("Copiar caminho") { copy(f.path) }
                Divider()
                Button("Apagar…", role: .destructive) { confirmDelete = f }
            }
        } primaryAction: { paths in
            guard let f = browser.visibleEntries.first(where: { paths.contains($0.path) }) else { return }
            if f.isDirectory { Task { await browser.navigate(to: f.path) } } else { edit(f) }
        }
    }

    private var dropHint: some View {
        VStack(spacing: DS.Space.s) {
            Image(systemName: "square.and.arrow.up").font(.title2).foregroundStyle(DS.accent)
            Text("Solte para enviar para \(browser.path)").font(.body.weight(.medium)).foregroundStyle(DS.accent)
            Text("Arquivos e pastas do Finder").font(.subheadline).foregroundStyle(DS.Label.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.accent.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DS.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).padding(DS.Space.l))
        .allowsHitTesting(false)
    }

    // MARK: Ações

    private func edit(_ f: RemoteFile) {
        browser.edit(f) { url in NSWorkspace.shared.open(url) }
    }

    private func chooseUpload() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Enviar"
        if panel.runModal() == .OK { browser.upload(panel.urls) }
    }

    private func chooseDownload(_ f: RemoteFile) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Baixar aqui"
        if panel.runModal() == .OK, let dir = panel.url { browser.download(f, toDirectory: dir) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// Transferências em andamento e recentes (rodapé do Figma 05).
private struct TransfersView: View {
    let browser: FileBrowser

    var body: some View {
        if !browser.transfers.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack {
                    Text("Transferências").font(.subheadline.weight(.semibold)).foregroundStyle(DS.Label.secondary)
                    Spacer()
                    if browser.transfers.contains(where: { $0.state != .running }) {
                        Button("Limpar") { browser.clearFinishedTransfers() }.buttonStyle(.borderless).font(.subheadline)
                    }
                }
                ForEach(browser.transfers.suffix(4)) { t in TransferRow(transfer: t) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(DS.Background.toolbar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

private struct TransferRow: View {
    let transfer: Transfer

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: transfer.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                    .foregroundStyle(DS.accent)
                Text(transfer.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(status).font(.subheadline).foregroundStyle(statusColor).monospacedDigit()
                if transfer.state == .running {
                    Button { transfer.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(DS.Label.tertiary).help("Cancelar")
                }
            }
            if transfer.state == .running {
                if let f = transfer.fraction { ProgressView(value: f).controlSize(.small) } else { ProgressView().controlSize(.small) }
            }
        }
    }

    private var status: String {
        switch transfer.state {
        case .running:
            let pct = transfer.fraction.map { "\(Int($0 * 100))% · " } ?? ""
            return pct + ByteCountFormatter.string(fromByteCount: Int64(transfer.speed), countStyle: .file) + "/s"
        case .done: return "concluído"
        case .cancelled: return "cancelado"
        case .failed(let m): return "falhou: \(m)"
        }
    }

    private var statusColor: AnyShapeStyle {
        switch transfer.state {
        case .failed: AnyShapeStyle(DS.Status.offline)
        case .done: AnyShapeStyle(DS.Status.online)
        default: AnyShapeStyle(DS.Label.secondary)
        }
    }
}

/// Breadcrumb sem depender do SSHKit na interface.
enum RemotePathComponents {
    static func of(_ path: String) -> [(name: String, path: String)] {
        var out: [(String, String)] = [("/", "/")]
        var current = ""
        for part in path.split(separator: "/") {
            current += "/" + part
            out.append((String(part), current))
        }
        return out
    }
}
