import AppKit
import SSHKit
import SwiftTerm
import SwiftUI

// TermLab — Fase 0: mede o SwiftTerm com saída pesada, local e via SSH.
// Sem interface caprichada: só o necessário para medir e decidir se troca de biblioteca.
//
//   swift run TermLab
//   TERMLAB_CONFIG=~/outro_config TERMLAB_KNOWN_HOSTS=~/outro_known_hosts swift run TermLab

@main
struct TermLabApp: App {
    init() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--bench") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let remote = args.indices.contains(i + 1) ? args[i + 1] : nil
            Task { @MainActor in
                await Headless.run(remote: remote)
                exit(0)
            }
            return
        }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("TermLab · Fase 0") {
            LabView().frame(minWidth: 900, minHeight: 560)
        }
    }
}

struct LabView: View {
    @State private var lab = Lab()
    @State private var target = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("alias do ~/.ssh/config ou user@host:porta", text: $target)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { lab.connect(target) }
                Button("Conectar") { lab.connect(target) }.keyboardShortcut(.return, modifiers: .command)
                Button("Desconectar") { lab.disconnect() }.disabled(lab.session == nil)
                Divider().frame(height: 18)
                Menu("Benchmark local") {
                    Button("Log colorido 50 MB") { lab.localBenchmark(.ansiLog, megabytes: 50) }
                    Button("Texto puro 100 MB") { lab.localBenchmark(.plain, megabytes: 100) }
                    Button("Redesenho tipo htop 20 MB") { lab.localBenchmark(.cursorHeavy, megabytes: 20) }
                }
                Menu("Remoto") {
                    Button("seq 1 3000000") { lab.sendLine("seq 1 3000000") }
                    Button("cat de 50 MB (base64)") { lab.sendLine("head -c 37000000 /dev/urandom | base64") }
                    Button("htop") { lab.sendLine("htop") }
                    Button("vim") { lab.sendLine("vim") }
                }.disabled(lab.session == nil)
                Toggle("Metal", isOn: $lab.useMetal).toggleStyle(.switch).fixedSize()
            }
            .padding(8)
            Divider()
            TerminalHost(lab: lab)
            Divider()
            HStack(spacing: 16) {
                Text(lab.status).lineLimit(1)
                Spacer()
                Text(lab.metrics).monospacedDigit()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
        }
        .task { lab.startMeters() }
    }
}

/// Liga a TerminalView do SwiftTerm ao Lab (teclado → sessão, bytes → tela).
struct TerminalHost: NSViewRepresentable {
    let lab: Lab

    func makeNSView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero, font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        view.terminalDelegate = lab
        lab.terminal = view
        lab.applyMetal()
        view.feed(text: "TermLab · Fase 0\r\nConecte num host ou rode um benchmark local.\r\n")
        return view
    }

    func updateNSView(_ nsView: TerminalView, context: Context) {}
}
