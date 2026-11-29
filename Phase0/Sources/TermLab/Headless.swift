import AppKit
import Foundation
import SSHKit
import SwiftTerm

/// `TermLab --bench [alias|user@host:porta]`: mede sem janela e imprime os números.
///
/// - Parser: usa `Terminal` (síncrono). O `TerminalView.feed` só enfileira para outra thread,
///   então cronometrar ele mede o enfileiramento, não o parsing.
/// - Remoto: mede o PTY via Citadel sem terminal (custo do SSH) e depois com o parser (custo total).
enum Headless {
    final class NullDelegate: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    @MainActor
    static func run(remote: String?) async {
        print("TermLab · benchmark sem janela\n")
        print("Parser do SwiftTerm (Terminal 160×50, síncrono):")
        let cases: [(Lab.Payload, Int)] = [(.plain, 100), (.ansiLog, 50), (.cursorHeavy, 20)]
        for (kind, mb) in cases {
            let data = Lab.makePayload(kind, bytes: mb * 1_048_576)
            let (s, mem0, mem1) = parse(data)
            print(String(format: "  %-12@ %4d MB  %6.2f s  %7.1f MB/s  memória %4.0f → %4.0f MB", "\(kind)", mb, s, Double(mb) / s, mem0, mem1))
        }

        guard let remote else { print("\n(passe um alias ou user@host:porta para medir via SSH)"); return }
        print("\nRemoto (\(remote)):")
        let env = ProcessInfo.processInfo.environment
        let config: SSHConfig = env["TERMLAB_CONFIG"].flatMap { try? String(contentsOfFile: SSHConfig.expandTilde($0), encoding: .utf8) }.map { SSHConfig(contents: $0) } ?? ((try? SSHConfig.loadDefault()) ?? SSHConfig(contents: ""))
        let kh: KnownHosts = env["TERMLAB_KNOWN_HOSTS"].map { KnownHosts(contents: (try? String(contentsOfFile: SSHConfig.expandTilde($0), encoding: .utf8)) ?? "") } ?? KnownHosts.loadDefault()
        do {
            let (t, report) = try await CitadelTransport.connect(to: Lab.parse(remote, config: config), config: config, knownHosts: kh, options: ConnectOptions())
            print(String(format: "  conectado em %.0f ms", report.connectSeconds * 1000))
            for (label, cmd) in [("seq 1 3000000", "seq 1 3000000"), ("base64 de 30 MB", "head -c 22000000 /dev/urandom | base64")] {
                for withParser in [false, true] {
                    let terminal = Terminal(delegate: NullDelegate(), options: TerminalOptions(cols: 160, rows: 50))
                    let shell = t.openShell(cols: 160, rows: 50, term: "xterm-256color")
                    shell.send(Data("stty -echo; \(cmd); exit\n".utf8))
                    let start = ContinuousClock.now
                    var bytes = 0
                    for await chunk in shell.output {
                        bytes += chunk.count
                        if withParser { terminal.terminalLock.withLock { terminal.feed(byteArray: [UInt8](chunk)) } }
                    }
                    let s = seconds(ContinuousClock.now - start)
                    print(String(format: "  PTY %-16@ %@  %5.1f MB  %6.2f s  %6.1f MB/s%@", label, withParser ? "+ parser" : "só SSH  ", Double(bytes) / 1_048_576, s, Double(bytes) / 1_048_576 / s, shell.error.map { " · erro: \($0)" } ?? ""))
                }
            }
            await t.close()
        } catch {
            print("  ✗ \(error)")
        }
    }

    static func parse(_ data: [UInt8]) -> (Double, Double, Double) {
        let terminal = Terminal(delegate: NullDelegate(), options: TerminalOptions(cols: 160, rows: 50))
        let mem0 = Lab.footprintMB()
        let start = ContinuousClock.now
        var i = 0
        while i < data.count {
            let end = min(i + 65_536, data.count)
            terminal.terminalLock.withLock { terminal.feed(buffer: data[i..<end]) }
            i = end
        }
        let elapsed = seconds(ContinuousClock.now - start)
        // Conferência: a última linha escrita tem que estar no buffer (prova que o parser rodou de verdade).
        let row = terminal.terminalLock.withLock { terminal.buffer.y }
        let line = terminal.terminalLock.withLock { (0..<min(60, terminal.cols)).compactMap { terminal.getText(col: $0, row: max(0, row - 1)) }.joined() }
        print("    última linha: \(line.trimmingCharacters(in: .whitespaces).prefix(60))")
        return (elapsed, mem0, Lab.footprintMB())
    }

    static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
