import Foundation
import SwiftData
import Testing
@testable import Core
@testable import SSHKit
@testable import Storage

@Suite("Gerar chave: guardar e instalar", .serialized)
@MainActor
struct KeyGenerationTests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @discardableResult
    func bash(_ script: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func instalaSemDuplicarNemGrudarNaUltimaLinha() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("novo/.ssh/authorized_keys").path
        let line = "ssh-ed25519 AAAAC3Nza teste'com aspas@mac"
        #expect(try bash(KeyInstaller.command(publicKey: line, file: file)).contains(KeyInstaller.installedMarker))
        #expect(try bash(KeyInstaller.command(publicKey: line, file: file)).contains(KeyInstaller.alreadyMarker))
        #expect(try String(contentsOfFile: file, encoding: .utf8) == line + "\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: file)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        // Arquivo que termina sem quebra de linha: a chave nova vai na linha de baixo.
        try "ssh-rsa AAAA velha".write(toFile: file, atomically: true, encoding: .utf8)
        try bash(KeyInstaller.command(publicKey: line, file: file))
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "ssh-rsa AAAA velha\n" + line + "\n")
    }

    @Test func guardaNoCofreEOpcionalmenteEmSSH() throws {
        let container = try LibraryStore.makeContainer(inMemory: true)
        let ctx = container.mainContext
        let vault = InMemoryVault()
        let ssh = try tempDir()
        defer { try? FileManager.default.removeItem(at: ssh) }

        #expect(KeyLibrary.suggestedName(for: .ed25519, context: ctx, sshDir: ssh) == "id_ed25519")
        let g = try KeyGenerator.generate(.ed25519, comment: "eu@mac")
        let rec = try KeyLibrary.save(g, name: "deploy_acme", requireUserPresence: true, alsoSaveToSSHDir: true,
                                      passphrase: "segredo", vault: vault, into: ctx, sshDir: ssh)
        #expect(rec.fingerprint == g.fingerprint && rec.publicKey == g.publicKeyLine && !rec.hasPassphrase)
        // No cofre vai sem cifra; em ~/.ssh, cifrada com a passphrase.
        let stored = String(decoding: try vault.read(ref: rec.secretRef, reason: "t"), as: UTF8.self)
        #expect(KeyLoader.inspect(text: stored)?.encrypted == false)
        let onDisk = try String(contentsOf: ssh.appendingPathComponent("deploy_acme"), encoding: .utf8)
        #expect(KeyLoader.inspect(text: onDisk)?.encrypted == true)
        #expect(try String(contentsOf: ssh.appendingPathComponent("deploy_acme.pub"), encoding: .utf8) == g.publicKeyLine + "\n")
        let mode = try FileManager.default.attributesOfItem(atPath: ssh.appendingPathComponent("deploy_acme").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        // Nome repetido e arquivo existente não sobrescrevem.
        #expect(throws: KeyLibrary.GenerateError.nameTaken("deploy_acme")) {
            try KeyLibrary.validateNew(name: "deploy_acme", alsoSaveToSSHDir: false, context: ctx, sshDir: ssh)
        }
        FileManager.default.createFile(atPath: ssh.appendingPathComponent("outra").path, contents: Data())
        #expect(throws: KeyLibrary.GenerateError.fileExists("~/.ssh/outra")) {
            try KeyLibrary.validateNew(name: "outra", alsoSaveToSSHDir: true, context: ctx, sshDir: ssh)
        }

        // Usar a chave num host que entrava por senha.
        let h = HostRecord(alias: "a", hostname: "h", user: "u")
        h.auth = .password
        h.identityFiles = ["~/.ssh/id_rsa"]
        KeyLibrary.use(rec, on: h)
        #expect(h.identityFiles == [rec.identityReference, "~/.ssh/id_rsa"] && h.auth == .key)
        withExtendedLifetime(container) {}
    }
}

/// Critério da onda 9: gerar uma chave, instalar pelo app e entrar com ela, sem terminal.
/// Precisa de E2E_AUTHORIZED_KEYS (o AuthorizedKeysFile do sshd de teste) para não mexer no ~/.ssh real.
@Suite("Gerar e instalar chave (E2E)", .enabled(if: ProcessInfo.processInfo.environment["E2E_AUTHORIZED_KEYS"] != nil))
@MainActor
struct KeyInstallE2ETests {
    @Test func geraInstalaEEntraComAChaveNova() async throws {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let user = String(target.split(separator: "@")[0])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        let authorized = try #require(env["E2E_AUTHORIZED_KEYS"])
        let original = try String(contentsOfFile: authorized, encoding: .utf8)
        defer { try? original.write(toFile: authorized, atomically: true, encoding: .utf8) }

        let vault = InMemoryVault()
        let manager = SessionManager(connector: CitadelConnector(), vault: vault, knownHostsURL: URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"])))
        let hostname = String(parts[0]), port = parts.count > 1 ? Int(parts[1])! : 22

        // 1. Gera e guarda no cofre.
        let container = try LibraryStore.makeContainer(inMemory: true)
        let g = try KeyGenerator.generate(.ed25519, comment: "gerada@teste")
        let rec = try KeyLibrary.save(g, name: "nova_e2e", requireUserPresence: true, alsoSaveToSSHDir: false, passphrase: nil,
                                      vault: vault, into: container.mainContext)
        var onlyNew = HostSpec(hostID: UUID(), alias: "e2e", chain: [ResolvedHost(alias: "e2e", hostname: hostname, port: port, user: user)], secretRef: nil)
        onlyNew.keychainKeys = [.init(name: rec.name, secretRef: rec.secretRef)]
        onlyNew.identitiesOnly = true

        // 2. Antes de instalar, só com ela não entra.
        let before = manager.open(onlyNew)
        #expect(await waitFor(before, timeout: .seconds(10)) { if case .connected = $0 { false } else if case .connecting = $0 { false } else { true } })
        #expect(before.state != .connected)
        before.close()

        // 3. Instala usando o acesso que já existe (a chave de teste em arquivo).
        let existing = HostSpec(hostID: UUID(), alias: "e2e",
                                chain: [ResolvedHost(alias: "e2e", hostname: hostname, port: port, user: user, identityFiles: env["E2E_KEY"].map { [$0] } ?? [])],
                                secretRef: nil)
        let run = BatchRun(title: "instalar", command: KeyInstaller.command(publicKey: rec.publicKey, file: authorized),
                           specs: [existing], mode: .parallel, manager: manager)
        run.start()
        #expect(await waitUntil(.seconds(15)) { !run.isRunning && run.results[0].state != .waiting })
        #expect(run.results[0].state == .success)
        #expect(run.results[0].output.contains(KeyInstaller.installedMarker))

        // 4. Agora entra só com a chave nova.
        let after = manager.open(onlyNew)
        #expect(await waitFor(after, timeout: .seconds(10)) { $0 == .connected })
        #expect(after.report?.authAttempts == ["keychain:ssh-ed25519:nova_e2e ✓"])
        after.close()
        withExtendedLifetime(container) {}
    }

    /// Critério da onda 10: a mesma coisa com a chave nascida no Secure Enclave.
    @Test(.enabled(if: KeyLibrary.secureEnclaveAvailable))
    func chaveDoChipInstalaEEntra() async throws {
        let env = ProcessInfo.processInfo.environment
        let target = try #require(env["E2E_SSH"])
        let user = String(target.split(separator: "@")[0])
        let parts = String(target.split(separator: "@")[1]).split(separator: ":")
        let authorized = try #require(env["E2E_AUTHORIZED_KEYS"])
        let original = try String(contentsOfFile: authorized, encoding: .utf8)
        defer { try? original.write(toFile: authorized, atomically: true, encoding: .utf8) }
        let vault = InMemoryVault()
        let manager = SessionManager(connector: CitadelConnector(), vault: vault, knownHostsURL: URL(fileURLWithPath: try #require(env["E2E_KNOWN_HOSTS"])))
        let hostname = String(parts[0]), port = parts.count > 1 ? Int(parts[1])! : 22

        let container = try LibraryStore.makeContainer(inMemory: true)
        // Sem Touch ID no teste (ninguém para pôr o dedo); o resto é igual.
        let g = try await KeyLibrary.generateInSecureEnclave(requireUserPresence: false, comment: "chip@teste")
        let rec = try KeyLibrary.save(g, name: "chip_e2e", requireUserPresence: false, alsoSaveToSSHDir: true, passphrase: nil,
                                      vault: vault, into: container.mainContext, sshDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(rec.isSecureEnclave && rec.originPath == nil) // nada vai para ~/.ssh
        #expect(rec.publicKey.hasPrefix("ecdsa-sha2-nistp256 "))

        let existing = HostSpec(hostID: UUID(), alias: "e2e",
                                chain: [ResolvedHost(alias: "e2e", hostname: hostname, port: port, user: user, identityFiles: env["E2E_KEY"].map { [$0] } ?? [])],
                                secretRef: nil)
        let run = BatchRun(title: "instalar", command: KeyInstaller.command(publicKey: rec.publicKey, file: authorized),
                           specs: [existing], mode: .parallel, manager: manager)
        run.start()
        #expect(await waitUntil(.seconds(15)) { !run.isRunning && run.results[0].state != .waiting })
        #expect(run.results[0].state == .success)

        var onlyChip = HostSpec(hostID: UUID(), alias: "e2e", chain: [ResolvedHost(alias: "e2e", hostname: hostname, port: port, user: user)], secretRef: nil)
        onlyChip.keychainKeys = [.init(name: rec.name, secretRef: rec.secretRef)]
        onlyChip.identitiesOnly = true
        let s = manager.open(onlyChip)
        #expect(await waitFor(s, timeout: .seconds(10)) { $0 == .connected })
        #expect(s.report?.authAttempts == ["keychain:ecdsa-sha2-nistp256:chip_e2e ✓"])
        s.close()
        withExtendedLifetime(container) {}
    }
}
