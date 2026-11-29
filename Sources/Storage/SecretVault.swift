import Foundation
import LocalAuthentication
import Security

/// Onde ficam senhas, passphrases e chaves privadas. O banco guarda só a referência (`ref`).
public protocol SecretVault: Sendable {
    func store(_ secret: Data, label: String, requireUserPresence: Bool) throws -> String
    func update(_ secret: Data, ref: String) throws
    /// Lê o segredo; pede Touch ID (ou senha do Mac) se o item exigir presença do usuário.
    func read(ref: String, reason: String) throws -> Data
    func delete(ref: String) throws
}

public enum VaultError: Error, Equatable, CustomStringConvertible {
    case notFound
    case authenticationFailed
    case keychain(OSStatus)

    public var description: String {
        switch self {
        case .notFound: "segredo não encontrado no Keychain"
        case .authenticationFailed: "autenticação cancelada ou recusada"
        case .keychain(let s): "Keychain: \(SecCopyErrorMessageString(s, nil) as String? ?? "erro \(s)")"
        }
    }
}

/// Cofre no Keychain do macOS (item genérico por segredo).
///
/// Enquanto o app não for assinado por uma equipe da Apple, não dá para usar o keychain de
/// proteção de dados com ACL biométrica (`SecAccessControl` + `.biometryCurrentSet`). Por isso
/// a presença do usuário é exigida pelo próprio app via `LAContext` antes de ler. Ver ONDAS.md.
public final class KeychainVault: SecretVault, @unchecked Sendable {
    public let service: String
    private let authenticate: @Sendable (String) -> Bool

    public init(service: String = "app.sshclient.dev.secrets",
                authenticate: @escaping @Sendable (String) -> Bool = KeychainVault.deviceOwnerAuthentication) {
        self.service = service
        self.authenticate = authenticate
    }

    public func store(_ secret: Data, label: String, requireUserPresence: Bool) throws -> String {
        let ref = UUID().uuidString
        var query = baseQuery(ref)
        query[kSecValueData as String] = secret
        query[kSecAttrLabel as String] = "Shellport: \(label)"
        // Marca no item se ele exige presença (comentário é metadado, não é segredo).
        query[kSecAttrComment as String] = requireUserPresence ? "presence" : ""
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        return ref
    }

    public func update(_ secret: Data, ref: String) throws {
        let status = SecItemUpdate(baseQuery(ref) as CFDictionary, [kSecValueData as String: secret] as CFDictionary)
        if status == errSecItemNotFound { throw VaultError.notFound }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    public func read(ref: String, reason: String) throws -> Data {
        var attrs = baseQuery(ref)
        attrs[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        var status = SecItemCopyMatching(attrs as CFDictionary, &item)
        if status == errSecItemNotFound { throw VaultError.notFound }
        guard status == errSecSuccess, let dict = item as? [String: Any] else { throw VaultError.keychain(status) }
        if (dict[kSecAttrComment as String] as? String) == "presence", !authenticate(reason) {
            throw VaultError.authenticationFailed
        }
        var query = baseQuery(ref)
        query[kSecReturnData as String] = true
        item = nil
        status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { throw VaultError.keychain(status) }
        return data
    }

    public func delete(ref: String) throws {
        let status = SecItemDelete(baseQuery(ref) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }

    private func baseQuery(_ ref: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: ref,
        ]
    }

    /// Touch ID, Apple Watch ou senha do Mac (o que o sistema oferecer).
    public static let deviceOwnerAuthentication: @Sendable (String) -> Bool = { reason in
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
            ok = success
            done.signal()
        }
        done.wait()
        return ok
    }
}

/// Cofre em memória, para testes e previews.
public final class InMemoryVault: SecretVault, @unchecked Sendable {
    private var items: [String: (Data, Bool)] = [:]
    private let lock = NSLock()
    public var allowPresence = true

    public init() {}

    public func store(_ secret: Data, label: String, requireUserPresence: Bool) throws -> String {
        let ref = UUID().uuidString
        lock.withLock { items[ref] = (secret, requireUserPresence) }
        return ref
    }

    public func update(_ secret: Data, ref: String) throws {
        try lock.withLock {
            guard let old = items[ref] else { throw VaultError.notFound }
            items[ref] = (secret, old.1)
        }
    }

    public func read(ref: String, reason: String) throws -> Data {
        try lock.withLock {
            guard let (data, presence) = items[ref] else { throw VaultError.notFound }
            if presence && !allowPresence { throw VaultError.authenticationFailed }
            return data
        }
    }

    public func delete(ref: String) throws {
        lock.withLock { _ = items.removeValue(forKey: ref) }
    }
}

/// Touch ID "uma vez por sessão do app" (Ajustes → Segurança): depois da primeira autenticação,
/// lê sem pedir de novo até o app ser bloqueado (`forget()`). Os segredos não ficam em cache, só a autorização.
public final class SessionPresenceVault: SecretVault, @unchecked Sendable {
    private let base: KeychainVault
    private let lock = NSLock()
    /// true = pedir só uma vez; false = pedir a cada leitura.
    public var oncePerAppSession: Bool {
        get { lock.withLock { _once } }
        set { lock.withLock { _once = newValue }; if !newValue { state.reset() } }
    }
    private var _once: Bool

    public init(service: String = "app.sshclient.dev.secrets", oncePerAppSession: Bool,
                authenticate: @escaping @Sendable (String) -> Bool = KeychainVault.deviceOwnerAuthentication) {
        _once = oncePerAppSession
        let state = AuthState()
        base = KeychainVault(service: service) { reason in
            if state.isAuthorized() { return true }
            let ok = authenticate(reason)
            if ok { state.markAuthorized() }
            return ok
        }
        self.state = state
    }
    private let state: AuthState

    /// Esquece a autorização (bloqueio do app, troca de ajuste).
    public func forget() { state.reset() }

    public func store(_ secret: Data, label: String, requireUserPresence: Bool) throws -> String {
        try base.store(secret, label: label, requireUserPresence: requireUserPresence)
    }
    public func update(_ secret: Data, ref: String) throws { try base.update(secret, ref: ref) }
    public func read(ref: String, reason: String) throws -> Data {
        if !oncePerAppSession { state.reset() }
        return try base.read(ref: ref, reason: reason)
    }
    public func delete(ref: String) throws { try base.delete(ref: ref) }

    final class AuthState: @unchecked Sendable {
        private let lock = NSLock()
        private var ok = false
        func isAuthorized() -> Bool { lock.withLock { ok } }
        func markAuthorized() { lock.withLock { ok = true } }
        func reset() { lock.withLock { ok = false } }
    }
}
