import AppKit

struct TabInfo: Decodable, Identifiable, Equatable {
    let id: Int
    /// Posição (0-based) na barra de abas da janela.
    let index: Int
    let title: String
    let url: String
}

struct WindowState: Decodable {
    let id: Int
    /// Em ordem de uso: 0 = aba ativa.
    var tabs: [TabInfo]
}

struct BrowserState: Decodable {
    let focusedWindowId: Int?
    var windows: [WindowState]
    /// Abas com um elemento em tela cheia (vídeo etc.).
    var fullscreenTabIds: [Int]?
}

/// Estado recebido da extensão, mais as miniaturas, que ficam em memória no app.
final class TabStore {
    private(set) var state: BrowserState?
    private(set) var lastUpdate: Date?
    private(set) var thumbs: [Int: NSImage] = [:]

    /// Aplica um estado novo e devolve os ids de abas que ainda não têm miniatura.
    func apply(_ newState: BrowserState) -> [Int] {
        state = newState
        lastUpdate = Date()
        let alive = Set(newState.windows.flatMap { $0.tabs.map(\.id) })
        thumbs = thumbs.filter { alive.contains($0.key) }
        return alive.filter { thumbs[$0] == nil }.sorted()
    }

    func setThumb(tabId: Int, dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
              let image = NSImage(data: data)
        else { return }
        thumbs[tabId] = image
    }

    func isFullscreen(tabId: Int) -> Bool {
        state?.fullscreenTabIds?.contains(tabId) ?? false
    }

    /// Abas da janela em foco, em ordem de uso.
    func focusedWindowTabs() -> [TabInfo]? {
        guard let state else { return nil }
        let window = state.windows.first { $0.id == state.focusedWindowId } ?? state.windows.first
        return window?.tabs
    }

    /// Todas as abas de todas as janelas, para a busca do ⌘T.
    func commandCandidates() -> [CommandParse.Candidate] {
        guard let state else { return [] }
        let focused = state.windows.first { $0.id == state.focusedWindowId }?.id ?? state.windows.first?.id
        return state.windows.flatMap { window in
            window.tabs.enumerated().map { position, tab in
                CommandParse.Candidate(tab: tab, windowId: window.id, mruPosition: position, inFocusedWindow: window.id == focused)
            }
        }
    }

    /// Atualização otimista depois de trocar de aba, antes de a extensão confirmar.
    func markActivated(tabId: Int) {
        guard var state else { return }
        for w in state.windows.indices {
            if let i = state.windows[w].tabs.firstIndex(where: { $0.id == tabId }) {
                let tab = state.windows[w].tabs.remove(at: i)
                state.windows[w].tabs.insert(tab, at: 0)
            }
        }
        self.state = state
    }
}
