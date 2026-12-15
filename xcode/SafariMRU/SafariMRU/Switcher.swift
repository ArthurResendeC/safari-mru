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
    private let activator: TabActivator
    private var session: Session?
    private var openWork: DispatchWorkItem?

    init(store: TabStore, overlay: OverlayController) {
        self.store = store
        self.overlay = overlay
        self.activator = TabActivator(store: store)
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
        activate(session.tabs[session.selected], from: session.tabs[0])
    }

    func cancelSession() {
        end()
    }

    private func pick(tabId: Int) {
        guard let session, let tab = session.tabs.first(where: { $0.id == tabId }) else { return }
        end()
        activate(tab, from: session.tabs[0])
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

    private func activate(_ tab: TabInfo, from current: TabInfo) {
        activator.activate(tab, from: current, anyWindow: false)
    }
}

/// Troca de aba pelo AppleScript. Se a aba atual tem vídeo em tela cheia, sai dela antes:
/// o Safari ignora a troca de aba nesse estado. Usado pelo Ctrl+Tab e pelo ⌘T.
final class TabActivator {
    /// Limite de espera pela confirmação de que a tela cheia acabou.
    private static let fullscreenExitTimeout: TimeInterval = 1.5
    /// Folga para a animação de saída da tela cheia terminar.
    private static let fullscreenExitSettle: TimeInterval = 0.35

    private let store: TabStore

    init(store: TabStore) {
        self.store = store
    }

    /// `current`: aba ativa da janela da frente, se conhecida.
    /// `anyWindow`: procura a aba em todas as janelas, não só na da frente.
    func activate(_ tab: TabInfo, from current: TabInfo?, anyWindow: Bool) {
        guard tab.id != current?.id else { return }

        // Vídeo (ou outro elemento) em tela cheia: sai com Esc, espera a extensão
        // confirmar e só então troca.
        if let current, store.isFullscreen(tabId: current.id) {
            SafariBridge.sendEscape()
            waitForFullscreenExit(of: current.id, deadline: Date().addingTimeInterval(Self.fullscreenExitTimeout)) { [weak self] in
                self?.switchTo(tab, anyWindow: anyWindow)
            }
            return
        }
        // Fora do callback do event tap, para não segurar o teclado.
        DispatchQueue.main.async { [weak self] in self?.switchTo(tab, anyWindow: anyWindow) }
    }

    private func switchTo(_ tab: TabInfo, anyWindow: Bool) {
        store.markActivated(tabId: tab.id)
        if anyWindow {
            SafariBridge.activateAnywhere(tab)
        } else {
            SafariBridge.activate(tab)
        }
    }

    private func waitForFullscreenExit(of tabId: Int, deadline: Date, then done: @escaping () -> Void) {
        if !store.isFullscreen(tabId: tabId) || Date() >= deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fullscreenExitSettle, execute: done)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitForFullscreenExit(of: tabId, deadline: deadline, then: done)
        }
    }
}
