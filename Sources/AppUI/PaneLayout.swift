import Foundation
import Observation

/// Painéis de uma janela de sessão (⌘D lado a lado, ⇧⌘D empilhado). Uma direção por janela.
@MainActor
@Observable
final class PaneLayout {
    enum Axis { case horizontal, vertical } // horizontal = lado a lado
    static let maxPanes = 4

    let root: UUID
    private(set) var panes: [UUID]
    var axis: Axis = .horizontal
    var active: UUID
    var showingFiles = false
    var showingSnippets = false
    /// Texto da seleção sendo salvo como snippet (abre a folha).
    var snippetDraft: String?

    init(root: UUID) {
        self.root = root
        self.panes = [root]
        self.active = root
    }

    func insert(_ id: UUID, after anchor: UUID) {
        let i = panes.firstIndex(of: anchor).map { $0 + 1 } ?? panes.count
        panes.insert(id, at: i)
        active = id
    }

    func remove(_ id: UUID) {
        guard let i = panes.firstIndex(of: id), panes.count > 1 else { return }
        panes.remove(at: i)
        if active == id { active = panes[min(i, panes.count - 1)] }
    }
}
