import AppKit
import Foundation
import Observation
import SSHKit
import SwiftTerm

@MainActor
@Observable
final class Lab: TerminalViewDelegate {
    enum Payload { case plain, ansiLog, cursorHeavy }

    @ObservationIgnored weak var terminal: TerminalView?
    @ObservationIgnored var transport: (any SSHTransport)?
    var session: ShellSession?
    var status = "Desconectado"
    var metrics = ""
    var useMetal = true { didSet { applyMetal() } }

    @ObservationIgnored private var bytesWindow = 0
    @ObservationIgnored private var bytesTotal = 0
    @ObservationIgnored private var peakMBps = 0.0
    @ObservationIgnored private var cols = 80
    @ObservationIgnored private var rows = 24

    // MARK: - Conexão

    func connect(_ target: String) {
        let target = target.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return }
        disconnect()
        status = "Conectando a \(target)…"
        let env = ProcessInfo.processInfo.environment
        let config: SSHConfig = {
            if let p = env["TERMLAB_CONFIG"], let text = try? String(contentsOfFile: SSHConfig.expandTilde(p), encoding: .utf8) {
                return SSHConfig(contents: text)
            }
            return (try? SSHConfig.loadDefault()) ?? SSHConfig(contents: "")
        }()
        let knownHosts: KnownHosts = env["TERMLAB_KNOWN_HOSTS"].map {
            KnownHosts(contents: (try? String(contentsOfFile: SSHConfig.expandTilde($0), encoding: .utf8)) ?? "")
        } ?? KnownHosts.loadDefault()
        let host = Lab.parse(target, config: config)

        Task {
            var options = ConnectOptions()
            options.passphrase = { path in Lab.askSecret("Passphrase de \((path as NSString).lastPathComponent)") }
            do {
                let (t, report) = try await Lab.connectAskingTrust(host, config: config, knownHosts: knownHosts, options: options)
                transport = t
                let s = t.openShell(cols: cols, rows: rows, term: "xterm-256color")
                session = s
                status = String(format: "Conectado a %@ em %.0f ms · %@", host.alias, report.connectSeconds * 1000, report.hostKey?.fingerprint ?? "")
                terminal?.feed(text: "\r\n\u{1b}[32m● conectado a \(host.alias)\u{1b}[0m\r\n")
                for await chunk in s.output {
                    bytesWindow += chunk.count
                    bytesTotal += chunk.count
                    terminal?.feed(byteArray: ArraySlice([UInt8](chunk)))
                }
                status = "Sessão encerrada" + (s.error.map { ": \($0)" } ?? "")
                session = nil
            } catch {
                status = "Falhou: \(error)"
                terminal?.feed(text: "\r\n\u{1b}[31m✗ \(error)\u{1b}[0m\r\n")
            }
        }
    }

    /// Conecta em modo estrito; se o host for desconhecido, mostra o fingerprint e pede confirmação (tela 06a).
    nonisolated static func connectAskingTrust(_ host: ResolvedHost, config: SSHConfig, knownHosts: KnownHosts, options: ConnectOptions) async throws -> (CitadelTransport, ConnectReport) {
        do {
            return try await CitadelTransport.connect(to: host, config: config, knownHosts: knownHosts, options: options)
        } catch SSHConnectError.failed(_, let underlying as HostKeyVerifier.Rejected, _) where underlying.observation.status == .unknown {
            let fp = underlying.observation.fingerprint
            let ok = await MainActor.run {
                let a = NSAlert()
                a.messageText = "Primeira conexão com \(host.alias)"
                a.informativeText = "A autenticidade de \(host.hostname) ainda não foi verificada.\n\n\(underlying.observation.keyType)\n\(fp)\n\nA Fase 0 não grava no known_hosts."
                a.addButton(withTitle: "Confiar e conectar")
                a.addButton(withTitle: "Cancelar")
                return a.runModal() == .alertFirstButtonReturn
            }
            guard ok else { throw underlying }
            var o = options; o.trust = .acceptNew
            return try await CitadelTransport.connect(to: host, config: config, knownHosts: knownHosts, options: o)
        }
    }

    func disconnect() {
        session?.close()
        session = nil
        if let t = transport { Task { await t.close() } }
        transport = nil
    }

    func sendLine(_ line: String) {
        session?.send(Data((line + "\n").utf8))
    }

    nonisolated static func parse(_ s: String, config: SSHConfig) -> ResolvedHost {
        guard s.contains("@") else { return config.resolve(s) }
        let parts = s.split(separator: "@", maxSplits: 1)
        var host = String(parts[1]); var port = 22
        if let c = host.lastIndex(of: ":"), let p = Int(host[host.index(after: c)...]) { port = p; host = String(host[..<c]) }
        var h = config.resolve(host)
        h.alias = s; h.user = String(parts[0]); h.port = port
        return h
    }

    nonisolated static func askSecret(_ title: String) -> String? {
        DispatchQueue.main.sync {
            let a = NSAlert()
            a.messageText = title
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            a.accessoryView = field
            a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancelar")
            a.window.initialFirstResponder = field
            return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
        }
    }

    // MARK: - Benchmark local (sem rede: mede só o emulador + render)

    func localBenchmark(_ kind: Payload, megabytes: Int) {
        guard let terminal else { return }
        let data = Lab.makePayload(kind, bytes: megabytes * 1_048_576)
        status = "Benchmark \(kind) \(megabytes) MB…"
        Task {
            let memBefore = Lab.footprintMB()
            let start = ContinuousClock.now
            let chunk = 64 * 1024
            var i = 0
            while i < data.count {
                let end = min(i + chunk, data.count)
                terminal.feed(byteArray: data[i..<end])
                bytesWindow += end - i
                i = end
                if i % (chunk * 16) == 0 { await Task.yield() } // deixa a tela desenhar
            }
            let d = ContinuousClock.now - start
            let s = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
            status = String(format: "%@ %d MB em %.2f s · %.0f MB/s · memória %.0f → %.0f MB · %@",
                            "\(kind)", megabytes, s, Double(megabytes) / s, memBefore, Lab.footprintMB(), useMetal ? "Metal" : "CoreGraphics")
        }
    }

    nonisolated static func makePayload(_ kind: Payload, bytes: Int) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(bytes + 256)
        var n = 0
        let levels = ["\u{1b}[32mINFO \u{1b}[0m", "\u{1b}[33mWARN \u{1b}[0m", "\u{1b}[31;1mERROR\u{1b}[0m"]
        while out.count < bytes {
            let line: String
            switch kind {
            case .plain:
                line = "linha \(n) lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod\r\n"
            case .ansiLog:
                line = "\u{1b}[2m2026-11-28 09:41:\(n % 60)\u{1b}[0m api[\(2211 + n % 7)]: \(levels[n % 13 == 0 ? 2 : (n % 5 == 0 ? 1 : 0)]) GET /v1/orders/\(n) 200 \(n % 97)ms\r\n"
            case .cursorHeavy:
                // Redesenha a tela inteira como htop: posiciona cursor, cores de fundo, barras.
                let row = n % 40 + 1
                let bar = String(repeating: "|", count: n % 60)
                line = "\u{1b}[\(row);1H\u{1b}[44;37m \(String(format: "%3d", row)) \u{1b}[0m\u{1b}[32m\(bar)\u{1b}[0m\u{1b}[K"
            }
            out.append(contentsOf: Array(line.utf8))
            n += 1
        }
        return out
    }

    // MARK: - Métricas

    func startMeters() {
        Task {
            while true {
                try? await Task.sleep(for: .seconds(1))
                let mbps = Double(bytesWindow) / 1_048_576
                peakMBps = max(peakMBps, mbps)
                bytesWindow = 0
                metrics = String(format: "%.1f MB/s (pico %.1f) · total %.0f MB · memória %.0f MB · %d×%d",
                                 mbps, peakMBps, Double(bytesTotal) / 1_048_576, Lab.footprintMB(), cols, rows)
            }
        }
    }

    func applyMetal() {
        guard let terminal else { return }
        do { try terminal.setUseMetal(useMetal) } catch { status = "Metal indisponível: \(error)"; useMetal = false }
    }

    /// Memória física do processo (o mesmo número do Monitor de Atividade).
    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    // MARK: - TerminalViewDelegate

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated {
            cols = newCols; rows = newRows
            session?.resize(cols: newCols, rows: newRows)
        }
    }

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        MainActor.assumeIsolated { session?.send(bytes) }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link) { MainActor.assumeIsolated { _ = NSWorkspace.shared.open(url) } }
    }
    nonisolated func bell(source: TerminalView) { MainActor.assumeIsolated { NSSound.beep() } }
    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
        }
    }
    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
