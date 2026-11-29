import Crypto
import Foundation
import SSHKit

// probe — Fase 0: testa a pilha SSH (Citadel) contra servidores reais.
//
//   swift run probe --all                       todos os hosts do ~/.ssh/config
//   swift run probe prod-api-01 staging-web     só estes aliases
//   swift run probe deploy@10.0.0.5:2222 -i ~/.ssh/id_ed25519
//
// Opções:
//   --accept-new      aceita host desconhecido (nunca aceita chave que mudou). Não grava no known_hosts.
//   --password        pede uma senha (usada depois das chaves)
//   --bench-mb N      mede vazão do canal com N MB de saída (padrão 20, 0 desliga)
//   --sftp-mb N       envia e baixa N MB via SFTP e confere o hash (padrão 4, 0 desliga)
//   --json arquivo    grava o relatório em JSON
//   -i arquivo        chave extra para hosts passados como user@host
//   --known-hosts f   usa outro arquivo known_hosts (padrão ~/.ssh/known_hosts)
//   -F arquivo        usa outro ssh_config (padrão ~/.ssh/config)
//   --no-agent        não usa o ssh-agent (SSH_AUTH_SOCK)
//   --identities-only com IdentityFile, só oferece essas chaves (inclusive do agent)

struct Args {
    var all = false
    var acceptNew = false
    var askPassword = false
    var benchMB = 20
    var sftpMB = 4
    var json: String?
    var identity: String?
    var knownHosts: String?
    var configFile: String?
    var noAgent = false
    var identitiesOnly = false
    var targets: [String] = []

    init(_ argv: [String]) {
        var it = argv.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--all": all = true
            case "--accept-new": acceptNew = true
            case "--password": askPassword = true
            case "--bench-mb": benchMB = Int(it.next() ?? "") ?? benchMB
            case "--sftp-mb": sftpMB = Int(it.next() ?? "") ?? sftpMB
            case "--json": json = it.next()
            case "-i": identity = it.next().map(SSHConfig.expandTilde)
            case "--no-agent": noAgent = true
            case "--identities-only": identitiesOnly = true
            case "-F": configFile = it.next().map(SSHConfig.expandTilde)
            case "--known-hosts": knownHosts = it.next().map(SSHConfig.expandTilde)
            case "-h", "--help":
                print("uso: probe [--all] [--accept-new] [--password] [--bench-mb N] [--sftp-mb N] [--json arquivo] [-i chave] [alias|user@host[:porta] ...]")
                exit(0)
            default: targets.append(a)
            }
        }
    }
}

struct HostResult: Codable {
    var alias: String
    var endpoint: String
    var ok: Bool
    var stage: String
    var error: String?
    var hops: [String] = []
    var hostKeyType: String?
    var hostKeyFingerprint: String?
    var hostKeyStatus: String?
    var authAttempts: [String] = []
    var keyWarnings: [String] = []
    var connectMs: Int?
    var execMs: Int?
    var remoteSystem: String?
    var sftpListMs: Int?
    var sftpEntries: Int?
    var sftpUploadMBps: Double?
    var sftpDownloadMBps: Double?
    var sftpRoundTripOK: Bool?
    var channelMBps: Double?
}

func prompt(_ message: String) -> String? {
    var buf = [CChar](repeating: 0, count: 1024)
    guard let p = readpassphrase(message, &buf, buf.count, 0) else { return nil }
    let s = String(cString: p)
    return s.isEmpty ? nil : s
}

func ms(_ d: Duration) -> Int { Int((Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000) }
func mbps(bytes: Int, _ d: Duration) -> Double {
    let s = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    return s > 0 ? (Double(bytes) / 1_048_576) / s : 0
}

func parseAdHoc(_ s: String, identity: String?) -> ResolvedHost? {
    guard s.contains("@") else { return nil }
    let parts = s.split(separator: "@", maxSplits: 1)
    var host = String(parts[1]); var port = 22
    if let colon = host.lastIndex(of: ":"), let p = Int(host[host.index(after: colon)...]) {
        port = p; host = String(host[..<colon])
    }
    return ResolvedHost(alias: s, hostname: host, port: port, user: String(parts[0]), identityFiles: identity.map { [$0] } ?? [])
}

let args = Args(CommandLine.arguments)
let config = try args.configFile.map { SSHConfig(contents: try String(contentsOfFile: $0, encoding: .utf8)) } ?? SSHConfig.loadDefault()
let knownHosts = args.knownHosts.map { KnownHosts(contents: (try? String(contentsOfFile: $0, encoding: .utf8)) ?? "") } ?? KnownHosts.loadDefault()

var hosts: [ResolvedHost] = []
if args.all { hosts = config.aliases.map { config.resolve($0) } }
for t in args.targets {
    if let h = parseAdHoc(t, identity: args.identity) { hosts.append(h) } else { hosts.append(config.resolve(t)) }
}
if hosts.isEmpty {
    print("Nenhum host. Use --all ou passe aliases. Aliases no ~/.ssh/config: \(config.aliases.joined(separator: ", "))")
    exit(1)
}

var options = ConnectOptions()
options.trust = args.acceptNew ? .acceptNew : .strict
options.useAgent = !args.noAgent
options.identitiesOnly = args.identitiesOnly
if args.askPassword { options.password = prompt("Senha SSH (usada após as chaves): ") }
let passphraseCache = PassphraseCache()
options.passphrase = { path in passphraseCache.get(path) }

final class PassphraseCache: @unchecked Sendable {
    private var cache: [String: String] = [:]
    private let lock = NSLock()
    func get(_ path: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let v = cache[path] { return v }
        let v = prompt("Passphrase de \((path as NSString).lastPathComponent): ")
        cache[path] = v
        return v
    }
}

print("Fase 0 · probe · \(hosts.count) host(s) · confiança: \(args.acceptNew ? "aceitar novos" : "só known_hosts")\n")
var results: [HostResult] = []

for host in hosts {
    var r = HostResult(alias: host.alias, endpoint: "\(host.user)@\(host.hostname):\(host.port)", ok: false, stage: "connect")
    print("▸ \(host.alias)  (\(r.endpoint)\(host.proxyJump.isEmpty ? "" : " via " + host.proxyJump.joined(separator: ",")))")
    let clock = ContinuousClock()
    do {
        let t0 = clock.now
        let (transport, report) = try await CitadelTransport.connect(to: host, config: config, knownHosts: knownHosts, options: options)
        r.connectMs = ms(clock.now - t0)
        r.hops = report.hops; r.authAttempts = report.authAttempts; r.keyWarnings = report.keyWarnings
        if let hk = report.hostKey { r.hostKeyType = hk.keyType; r.hostKeyFingerprint = hk.fingerprint; r.hostKeyStatus = "\(hk.status)" }
        print("  ✓ conectado em \(r.connectMs!) ms · chave do host \(r.hostKeyType ?? "?") \(r.hostKeyFingerprint ?? "") [\(r.hostKeyStatus ?? "?")]")
        print("    auth: \(r.authAttempts.joined(separator: " → "))")
        defer { Task { await transport.close() } }

        r.stage = "exec"
        let t1 = clock.now
        let (out, code) = try await transport.exec("uname -srm")
        r.execMs = ms(clock.now - t1)
        r.remoteSystem = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        print("  ✓ exec em \(r.execMs!) ms · \(r.remoteSystem ?? "") (exit \(code))")

        r.stage = "sftp"
        let t2 = clock.now
        let entries = try await transport.listDirectory(".")
        r.sftpListMs = ms(clock.now - t2); r.sftpEntries = entries.count
        print("  ✓ SFTP list em \(r.sftpListMs!) ms · \(entries.count) itens")

        if args.sftpMB > 0 {
            var payload = Data(count: args.sftpMB * 1_048_576)
            payload.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
            let remote = ".phase0-probe-\(UUID().uuidString.prefix(8))"
            let t3 = clock.now
            try await transport.upload(payload, to: remote)
            r.sftpUploadMBps = mbps(bytes: payload.count, clock.now - t3)
            let t4 = clock.now
            let back = try await transport.download(remote)
            r.sftpDownloadMBps = mbps(bytes: back.count, clock.now - t4)
            r.sftpRoundTripOK = SHA256.hash(data: back) == SHA256.hash(data: payload)
            try? await transport.remove(remote)
            print(String(format: "  %@ SFTP %d MB · envio %.1f MB/s · download %.1f MB/s · hash %@", r.sftpRoundTripOK! ? "✓" : "✗", args.sftpMB, r.sftpUploadMBps!, r.sftpDownloadMBps!, r.sftpRoundTripOK! ? "ok" : "DIFERENTE"))
        }

        if args.benchMB > 0 {
            r.stage = "bench"
            let t5 = clock.now
            let n = try await transport.execCountingBytes("head -c \(args.benchMB * 1_048_576) /dev/zero")
            r.channelMBps = mbps(bytes: n, clock.now - t5)
            print(String(format: "  ✓ canal: %d MB em %.1f MB/s", n / 1_048_576, r.channelMBps!))
        }
        r.ok = (r.sftpRoundTripOK ?? true)
        r.stage = "done"
    } catch let e as SSHConnectError {
        r.error = e.description
        if case .failed(_, _, let report) = e {
            r.hops = report.hops; r.authAttempts = report.authAttempts; r.keyWarnings = report.keyWarnings
            if let hk = report.hostKey { r.hostKeyType = hk.keyType; r.hostKeyFingerprint = hk.fingerprint; r.hostKeyStatus = "\(hk.status)" }
        }
        if case .failed(_, let underlying, _) = e, "\(underlying)".contains("allAuthenticationOptionsFailed") {
            r.error = "servidor recusou as credenciais para o usuário \(host.user)"
            print("  ✗ \(host.alias): o servidor recusou as credenciais para o usuário \"\(host.user)\"")
            if host.userIsDefault {
                print("    ⓘ o ~/.ssh/config não define User para este host; foi usado o usuário do Mac (o OpenSSH faz igual).")
            }
        } else if case .failed(_, let underlying, _) = e, "\(underlying)".contains("Connection refused") {
            r.error = "conexão recusada em \(host.hostname):\(host.port)"
            print("  ✗ \(host.alias): conexão recusada em \(host.hostname):\(host.port) (nada escutando nessa porta)")
        } else {
            print("  ✗ \(e)")
        }
        if !r.authAttempts.isEmpty { print("    auth tentada: \(r.authAttempts.joined(separator: " → "))") }
    } catch {
        r.error = "\(error)"
        print("  ✗ falhou em \(r.stage): \(error)")
    }
    for w in r.keyWarnings { print("    ⚠︎ \(w)") }
    results.append(r)
    print("")
}

let ok = results.filter(\.ok).count
print("Resumo: \(ok)/\(results.count) hosts ok")
for r in results where !r.ok { print("  ✗ \(r.alias) — \(r.stage): \(r.error ?? "")") }

if let path = args.json {
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(results).write(to: URL(fileURLWithPath: SSHConfig.expandTilde(path)))
    print("Relatório: \(path)")
}
exit(ok == results.count ? 0 : 2)
