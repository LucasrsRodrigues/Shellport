import AppKit
import Carbon.HIToolbox

/// Atalhos que funcionam com o app em segundo plano (Figma 19a/19b).
/// O RegisterEventHotKey do Carbon não pede a permissão de Acessibilidade, diferente de
/// monitorar o teclado inteiro: o sistema só avisa quando a combinação exata é apertada.
@MainActor
final class GlobalHotKeys {
    static let shared = GlobalHotKeys()

    struct Combo: Hashable {
        let keyCode: UInt32
        let modifiers: UInt32
        /// ⌃⌥Espaço
        static let launcher = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))
        /// ⌃⌥1…9
        static func favorite(_ n: Int) -> Combo {
            let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            return Combo(keyCode: UInt32(codes[n - 1]), modifiers: UInt32(controlKey | optionKey))
        }
    }

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: @MainActor () -> Void] = [:]
    private var installed = false
    /// Combinações que outro app já tinha registrado (o registro falha).
    private(set) var conflicts: Set<Combo> = []

    /// Registra; devolve false se a combinação já é de outro app.
    @discardableResult
    func register(_ id: UInt32, _ combo: Combo, handler: @escaping @MainActor () -> Void) -> Bool {
        installHandlerIfNeeded()
        unregister(id)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x5353_4843), id: id) // "SSHC"
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            conflicts.insert(combo)
            return false
        }
        conflicts.remove(combo)
        refs[id] = ref
        handlers[id] = handler
        return true
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    func unregister(where predicate: (UInt32) -> Bool) {
        for id in refs.keys where predicate(id) { unregister(id) }
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKeys.shared.fire(id) } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
