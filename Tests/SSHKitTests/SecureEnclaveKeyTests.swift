import Foundation
import Testing
@testable import SSHKit

@Suite("Secure Enclave", .enabled(if: SecureEnclaveKey.isAvailable))
struct SecureEnclaveKeyTests {
    @Test func geraLeECarrega() throws {
        let g = try SecureEnclaveKey.generate(requireUserPresence: false, comment: "eu@mac")
        #expect(SecureEnclaveKey.isSecureEnclave(g.privateKey))
        #expect(g.publicKeyLine.hasPrefix("ecdsa-sha2-nistp256 ") && g.publicKeyLine.hasSuffix(" eu@mac"))
        // O texto guardado não contém a chave privada em claro: só o blob do chip e a pública.
        #expect(!g.privateKey.contains("OPENSSH PRIVATE KEY"))
        let info = try #require(KeyLoader.inspect(text: g.privateKey))
        #expect(info.type == "ecdsa-sha2-nistp256" && info.fingerprint == g.fingerprint)
        let k = try KeyLoader.load(text: g.privateKey, label: "chip", passphrase: { _ in nil })
        #expect(k.kind == "ecdsa-sha2-nistp256")
        // Blob adulterado não carrega.
        let broken = g.privateKey.replacingOccurrences(of: "Public:", with: "Publico:")
        #expect(throws: (any Error).self) { _ = try KeyLoader.load(text: broken, label: "x", passphrase: { _ in nil }) }
    }
}
