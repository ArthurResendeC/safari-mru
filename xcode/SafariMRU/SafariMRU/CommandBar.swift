import AppKit
import Observation
import SwiftUI
import os.log

private enum Metrics {
    static let width: CGFloat = 680
    static let inputHeight: CGFloat = 58
    static let rowHeight: CGFloat = 40
    static let listPadding: CGFloat = 8
    static let radius: CGFloat = 16
    /// Distância do topo da janela do Safari até o painel, em fração da altura.
    static let topFraction: CGFloat = 0.22
}

/// Uma linha da barra do ⌘T.
enum CommandRow: Equatable {
    case tab(TabInfo, otherWindow: Bool)
    /// Página do histórico do Safari.
    case history(HistoryEntry)
    case newTab
    /// "gh" + Enter: trava o modo.
    case enterMode(key: String, mode: CommandMode)
    /// "gh foo": abre a URL do modo.
    case modeQuery(label: String, query: String, url: String)
    case openURL(String)
    case search(String)
    case suggestion(String)
}

@Observable
final class CommandBarModel {
    var query = ""
    var rows: [CommandRow] = []
    var selected = 0
    /// Nome do modo travado (badge), se houver.
    var modeLabel: String?
    /// Incrementado a cada abertura, para a view pôr o foco no campo.
    var focusRequest = 0
}

/// Barra de comandos do ⌘T: busca abas abertas, sugestões do Google, URLs e modos com prefixo.
final class CommandBarController {
    private static let log = Logger(subsystem: "SafariMRU", category: "commandbar")
    private static let maxRows = 9
    private static let maxRecent = 5
    private static let maxSuggestions = 5
    private static let maxTabs = 5
    private static let maxHistory = 4
    private static let suggestDelay: Duration = .milliseconds(150)

    private let store: TabStore
    private let activator: TabActivator
    private let history: SafariHistory
    private let model = CommandBarModel()
    private lazy var panel: KeyPanel = makePanel()

    private var modes: [String: CommandMode] = [:]
    /// Modo travado com "prefixo + Enter".
    private var lockedMode: String?
    private var suggestions: [String] = []
    private var suggestTask: Task<Void, Never>?
    private var historyResults: [HistoryEntry] = []
    private var historyTask: Task<Void, Never>?
    private var keyMonitor: Any?
    /// O usuário mexeu na seleção (setas) desde a última mudança do texto.
    private var selectionMoved = false
    /// Topo do painel, fixo enquanto a altura muda com o número de linhas.
    private var panelTop: CGFloat = 0

    var isVisible: Bool { panel.isVisible }

    init(store: TabStore, activator: TabActivator, history: SafariHistory) {
        self.store = store
        self.activator = activator
        self.history = history

        // Trocou para outro app: fecha sem devolver o foco ao Safari.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isSafari = app.flatMap(\.bundleIdentifier).map(KeyboardTap.safariBundleIDs.contains) ?? false
            MainActor.assumeIsolated { if !isSafari { self?.hide(restoreFocus: false) } }
        }
    }

    // MARK: - Atalho

    /// Chamado pelo event tap no ⌘T. Devolve true se o evento foi tratado (e deve ser engolido).
    func handleCommandT(isRepeat: Bool) -> Bool {
        if isVisible {
            // ⌘T de novo: a aba nova nativa, como se a barra não existisse.
            if !isRepeat { runNewTab() }
            return true
        }
        // Sem dados da extensão, o ⌘T segue para o Safari.
        guard store.state != nil, let frame = SafariBridge.frontWindowFrame() else { return false }
        if isRepeat { return true }
        DispatchQueue.main.async { [weak self] in self?.show(over: frame) }
        return true
    }

    // MARK: - Mostrar e esconder

    private func show(over window: NSRect) {
        modes = CommandConfig.loadModes()
        lockedMode = nil
        suggestions = []
        historyResults = []
        model.modeLabel = nil
        model.query = ""
        rebuild()

        panelTop = window.maxY - window.height * Metrics.topFraction
        let x = window.midX - Metrics.width / 2
        panel.setFrame(NSRect(x: x, y: panelTop - height(), width: Metrics.width, height: height()), display: false)
        panel.makeKeyAndOrderFront(nil)
        model.focusRequest += 1

        if keyMonitor == nil {
            // Monitores locais rodam na main thread.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleKey(event) ?? event
            }
        }
    }

    /// `restoreFocus`: devolve o teclado ao Safari (Esc, ou depois de executar uma linha).
    func hide(restoreFocus: Bool) {
        guard isVisible else { return }
        suggestTask?.cancel()
        suggestTask = nil
        historyTask?.cancel()
        historyTask = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        panel.orderOut(nil)
        if restoreFocus,
           let safari = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first {
            NSApp.yieldActivation(to: safari)
            safari.activate()
        }
    }

    private func height() -> CGFloat {
        let rows = CGFloat(model.rows.count)
        return Metrics.inputHeight + (rows > 0 ? 1 + Metrics.listPadding * 2 + rows * Metrics.rowHeight : 0)
    }

    private func resize() {
        guard isVisible else { return }
        var frame = panel.frame
        frame.size.height = height()
        frame.origin.y = panelTop - frame.height
        panel.setFrame(frame, display: true)
    }

    // MARK: - Linhas

    /// Texto e modo atuais: o travado, ou o prefixo digitado ("gh foo").
    private func parsedQuery() -> (mode: String?, rest: String) {
        if let lockedMode { return (lockedMode, CommandParse.trim(model.query)) }
        return CommandParse.split(model.query, modes: modes)
    }

    private func buildRows() -> [CommandRow] {
        let (modeKey, rest) = parsedQuery()

        if let modeKey, let mode = modes[modeKey] {
            if rest.isEmpty {
                return lockedMode == nil ? [.enterMode(key: modeKey, mode: mode)] : []
            }
            return [.modeQuery(label: mode.label, query: rest, url: CommandParse.modeURL(mode, rest))]
        }

        let candidates = store.commandCandidates()

        if rest.isEmpty {
            let recent = candidates
                .filter { $0.inFocusedWindow && $0.mruPosition > 0 }
                .sorted { $0.mruPosition < $1.mruPosition }
                .prefix(Self.maxRecent)
                .map { CommandRow.tab($0.tab, otherWindow: false) }
            return recent + [.newTab]
        }

        // Fixas: abrir a URL digitada e buscar o texto como está.
        var fixed: [CommandRow] = []
        if CommandParse.isURL(rest) { fixed.append(.openURL(CommandParse.toURL(rest))) }
        fixed.append(.search(rest))

        // Ordem: histórico, URL/busca, sugestões e, por último, abas abertas que contêm o texto.
        // Uma página do histórico que já está aberta fica na posição do histórico,
        // mas vira a aba (Enter troca para ela em vez de abrir outra igual).
        var openTabs: [String: CommandParse.Candidate] = [:]
        for c in candidates {
            let key = Self.normalized(c.tab.url)
            // Prefere a aba da janela em foco, depois a usada mais recentemente.
            if let current = openTabs[key],
               current.inFocusedWindow && !c.inFocusedWindow
                || (current.inFocusedWindow == c.inFocusedWindow && current.mruPosition <= c.mruPosition) {
                continue
            }
            openTabs[key] = c
        }

        let rankedTabs = CommandParse.rank(candidates, query: rest).prefix(Self.maxTabs)
        let visited = historyResults
            .prefix(min(Self.maxHistory, Self.maxRows - rankedTabs.count - fixed.count))
            .map { entry -> CommandRow in
                guard let open = openTabs[Self.normalized(entry.url)] else { return .history(entry) }
                return .tab(open.tab, otherWindow: !open.inFocusedWindow)
            }
        // Abas que já apareceram no lugar do histórico não se repetem no fim.
        let tabs = rankedTabs
            .map { CommandRow.tab($0.tab, otherWindow: !$0.inFocusedWindow) }
            .filter { !visited.contains($0) }
        let room = Self.maxRows - tabs.count - visited.count - fixed.count
        let suggested = suggestions.prefix(max(0, room)).map(CommandRow.suggestion)
        // Texto com cara de URL: "Abrir" fica no topo, para o histórico não tomar o Enter
        // ("apple.com" abre apple.com, não apple.com/iphone).
        if case .openURL = fixed.first {
            return [fixed[0]] + visited + fixed.dropFirst() + suggested + tabs
        }
        return visited + fixed + suggested + tabs
    }

    private static func normalized(_ url: String) -> String {
        url.hasSuffix("/") ? String(url.dropLast()) : url
    }

    /// `keepSelection`: resultados assíncronos (histórico, sugestões) chegaram. A seleção
    /// só fica onde está se o usuário a moveu; senão volta ao topo, onde está o melhor resultado.
    private func rebuild(keepSelection: Bool = false) {
        let previous = model.rows.indices.contains(model.selected) ? model.rows[model.selected] : nil
        model.rows = buildRows()
        if !keepSelection { selectionMoved = false }
        if keepSelection, selectionMoved, let previous, let i = model.rows.firstIndex(of: previous) {
            model.selected = i
        } else {
            model.selected = 0
        }
        resize()
    }

    fileprivate func queryChanged() {
        suggestions = []
        historyResults = []
        rebuild()
        searchHistory()
        scheduleSuggestions()
    }

    // MARK: - Histórico do Safari

    private func searchHistory() {
        historyTask?.cancel()
        historyTask = nil
        let (mode, rest) = parsedQuery()
        guard mode == nil, !rest.isEmpty else { return }

        let query = model.query
        historyTask = Task { [weak self, history] in
            let found = await history.search(rest, limit: Self.maxHistory + Self.maxTabs)
            guard !Task.isCancelled, let self, self.isVisible, self.model.query == query else { return }
            self.historyResults = found
            self.rebuild(keepSelection: true)
        }
    }

    // MARK: - Sugestões do Google

    private func scheduleSuggestions() {
        suggestTask?.cancel()
        suggestTask = nil
        let (mode, rest) = parsedQuery()
        // Bangs ("!gh foo") vão direto para o unduck; sugestões do Google não ajudam.
        guard mode == nil, !rest.isEmpty, !rest.hasPrefix("!"), !CommandParse.isURL(rest) else { return }

        let query = model.query
        let url = URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&ie=utf-8&oe=utf-8&q="
            + CommandParse.encode(rest))!
        suggestTask = Task { [weak self] in
            try? await Task.sleep(for: Self.suggestDelay)
            guard !Task.isCancelled,
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  !Task.isCancelled,
                  let self, self.isVisible, self.model.query == query
            else { return }
            self.suggestions = Self.parseSuggestions(data, excluding: rest)
            self.rebuild(keepSelection: true)
        }
    }

    /// Formato do client=firefox: ["consulta", ["sugestão 1", "sugestão 2", ...]].
    private static func parseSuggestions(_ data: Data, excluding query: String) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count > 1, let list = json[1] as? [String]
        else { return [] }
        let q = query.lowercased()
        return Array(list.filter { $0.lowercased() != q }.prefix(maxSuggestions))
    }

    // MARK: - Teclado

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel else { return event }
        // Composição de acentos em andamento: deixa o campo tratar.
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 125: move(1); return nil                     // ↓
        case 126: move(-1); return nil                    // ↑
        case 53: hide(restoreFocus: true); return nil     // Esc
        case 36, 76: execute(model.selected); return nil  // Return, Enter
        case 51 where model.query.isEmpty && lockedMode != nil: // Backspace no campo vazio
            exitMode()
            return nil
        default:
            if flags == .control, let c = event.charactersIgnoringModifiers {
                if c == "n" { move(1); return nil }
                if c == "p" { move(-1); return nil }
            }
            return event
        }
    }

    private func move(_ delta: Int) {
        let count = model.rows.count
        guard count > 0 else { return }
        model.selected = ((model.selected + delta) % count + count) % count
        selectionMoved = true
    }

    private func exitMode() {
        lockedMode = nil
        model.modeLabel = nil
        rebuild()
    }

    // MARK: - Ações

    fileprivate func execute(_ index: Int) {
        guard model.rows.indices.contains(index) else { return }
        switch model.rows[index] {
        case .enterMode(let key, let mode):
            lockedMode = key
            model.modeLabel = mode.label
            if model.query.isEmpty { rebuild() } else { model.query = "" } // onChange reconstrói

        case .tab(let tab, _):
            let current = store.focusedWindowTabs()?.first
            hide(restoreFocus: true)
            activator.activate(tab, from: current, anyWindow: true)

        case .newTab:
            runNewTab()

        case .modeQuery(_, _, let url), .openURL(let url):
            open(url)

        case .history(let entry):
            open(entry.url)

        case .search(let text), .suggestion(let text):
            open(CommandParse.searchURL(text))
        }
    }

    private func open(_ url: String) {
        hide(restoreFocus: true)
        DispatchQueue.main.async { SafariBridge.open(url: url) }
    }

    private func runNewTab() {
        hide(restoreFocus: true)
        // Dá tempo de o Safari voltar a ter o teclado antes do ⌘T sintético.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { SafariBridge.sendNativeNewTab() }
    }

    // MARK: - Painel

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: CommandBarView(
            model: model,
            onQueryChange: { [weak self] in self?.queryChanged() },
            onPick: { [weak self] i in self?.execute(i) }
        ))

        // Clique fora (em outra janela): fecha sem mexer no foco.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide(restoreFocus: false) }
        }
        return panel
    }
}

/// Painel sem borda que recebe o teclado sem ativar o app: o Safari segue como app da frente.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - SwiftUI

private struct CommandBarView: View {
    @Bindable var model: CommandBarModel
    let onQueryChange: () -> Void
    let onPick: (Int) -> Void

    @FocusState private var focused: Bool

    private var placeholder: String {
        if let label = model.modeLabel { return "Buscar em \(label)…" }
        return "Buscar abas, na web (!bangs) ou digitar uma URL"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if let label = model.modeLabel {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor))
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                TextField(placeholder, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .focused($focused)
            }
            .padding(.horizontal, 18)
            .frame(height: Metrics.inputHeight)

            if !model.rows.isEmpty {
                Divider().opacity(0.5)
                VStack(spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.offset) { i, row in
                        RowView(row: row, selected: i == model.selected)
                            .contentShape(Rectangle())
                            .onTapGesture { onPick(i) }
                    }
                }
                .padding(Metrics.listPadding)
            }
        }
        .frame(width: Metrics.width, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(VisualEffect(cornerRadius: Metrics.radius))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        )
        .onChange(of: model.query) { onQueryChange() }
        .onChange(of: model.focusRequest) { focused = true }
        .onAppear { focused = true }
    }
}

private struct RowView: View {
    let row: CommandRow
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 20, height: 20)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 8)
            if let tag {
                Text(tag)
                    .font(.system(size: 11))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(selected ? 0.12 : 0))
        )
    }

    @ViewBuilder private var icon: some View {
        switch row {
        case .tab(let tab, _): LetterIcon(tab: tab, size: 18)
        case .openURL(let url): LetterIcon(url: url, size: 18)
        case .history(let entry): LetterIcon(url: entry.url, title: entry.title, size: 18)
        case .newTab: symbol("plus")
        case .enterMode: symbol("command")
        case .modeQuery: symbol("arrow.up.right.square")
        case .search, .suggestion: symbol("magnifyingglass")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
    }

    private var title: String {
        switch row {
        case .tab(let tab, _): tab.title
        case .newTab: "Nova aba"
        case .enterMode(_, let mode): mode.label
        case .modeQuery(let label, let query, _): "\(label): \(query)"
        case .openURL(let url): url
        case .history(let entry): entry.title.isEmpty ? entry.url : entry.title
        case .search(let text): "Buscar: \(text)"
        case .suggestion(let text): text
        }
    }

    private var subtitle: String? {
        switch row {
        case .tab(let tab, _): Self.host(tab.url) ?? tab.url
        case .history(let entry): entry.url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        case .enterMode: "Enter, depois digite a busca"
        case .modeQuery(_, _, let url): Self.host(url)
        default: nil
        }
    }

    private var tag: String? {
        switch row {
        case .tab(_, let other): other ? "Outra janela" : "Aba"
        case .newTab: "⌘T"
        case .enterMode: "Modo"
        case .modeQuery: "Abrir"
        case .openURL: "Abrir"
        case .history: "Histórico"
        case .search: "Buscar"
        case .suggestion: "Google"
        }
    }

    private static func host(_ url: String) -> String? {
        URL(string: url)?.host()?.replacingOccurrences(of: "www.", with: "")
    }
}
