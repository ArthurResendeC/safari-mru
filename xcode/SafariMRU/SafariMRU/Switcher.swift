import AppKit

/// Lógica da sessão de Ctrl+Tab: mesma semântica da fase 1 (content.ts).
final class Switcher: KeyboardTapDelegate {
    /// Tempo segurando Ctrl antes de mostrar o overlay (toque rápido troca direto).
    private static let openDelay: TimeInterval = 0.1

    private struct Session {
        let tabs: [TabInfo]
        /// Passos a partir da aba atual: 1 = anterior na ordem de uso, -1 = a mais antiga.
        var steps: Int
        var selected: Int { ((steps % tabs.count) + tabs.count) % tabs.count }
    }

    private let store: TabStore
    private let overlay: OverlayController
    private var session: Session?
    private var openWork: DispatchWorkItem?

    init(store: TabStore, overlay: OverlayController) {
        self.store = store
        self.overlay = overlay
        overlay.onPick = { [weak self] tabId in self?.pick(tabId: tabId) }
    }

    var isSessionActive: Bool { session != nil }

    func tabPressed(shift: Bool) -> Bool {
        if var session {
            session.steps += shift ? -1 : 1
            self.session = session
            overlay.select(session.selected)
            return true
        }

        // Sem dados da extensão: deixa o evento passar para a fase 1 (content script).
        guard let tabs = store.focusedWindowTabs(), tabs.count >= 2 else { return false }

        session = Session(tabs: tabs, steps: shift ? -1 : 1)
        let work = DispatchWorkItem { [weak self] in self?.showOverlay() }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.openDelay, execute: work)
        return true
    }

    func controlReleased() {
        guard let session else { return }
        end()
        activate(session.tabs[session.selected])
    }

    func cancelSession() {
        end()
    }

    private func pick(tabId: Int) {
        guard let tab = session?.tabs.first(where: { $0.id == tabId }) else { return }
        end()
        activate(tab)
    }

    private func showOverlay() {
        guard let session else { return }
        overlay.show(tabs: session.tabs, thumbs: store.thumbs, selected: session.selected)
    }

    private func end() {
        openWork?.cancel()
        openWork = nil
        session = nil
        overlay.hide()
    }

    private func activate(_ tab: TabInfo) {
        store.markActivated(tabId: tab.id)
        // Fora do callback do event tap, para não segurar o teclado.
        DispatchQueue.main.async { SafariBridge.activate(tab) }
    }
}
