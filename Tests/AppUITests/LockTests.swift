import Foundation
import Testing
@testable import AppUI

@Suite("Bloqueio por inatividade")
struct LockRuleTests {
    @Test func bloqueiaSoDepoisDoLimiteENuncaComZero() {
        let now = Date()
        #expect(!AppLock.shouldLock(now: now, lastActivity: now.addingTimeInterval(-14 * 60), minutes: 15))
        #expect(AppLock.shouldLock(now: now, lastActivity: now.addingTimeInterval(-15 * 60), minutes: 15))
        #expect(!AppLock.shouldLock(now: now, lastActivity: .distantPast, minutes: 0))
    }
}
