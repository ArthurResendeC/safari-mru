import AppKit
import Carbon
import os.log

/// Troca de aba no Safari via AppleScript (precisa da permissão de Automação).
/// Não depende do service worker da extensão estar vivo.
enum SafariBridge {
    private static let log = Logger(subsystem: "SafariMRU", category: "safari")

    /// Ativa a aba de índice `index` (0-based) da janela da frente. Confere pela URL;
    /// se o índice não bater, procura a URL na janela; em último caso, usa o índice.
    private static let source = """
    on activatetab(idx, theURL)
        tell application "Safari"
            set w to front window
            set n to count of tabs of w
            if idx ≤ n then
                if (URL of tab idx of w) is theURL then
                    set current tab of w to tab idx of w
                    return "index"
                end if
            end if
            repeat with t in tabs of w
                if (URL of t) is theURL then
                    set current tab of w to t
                    return "url"
                end if
            end repeat
            if idx ≤ n then
                set current tab of w to tab idx of w
                return "index-fallback"
            end if
        end tell
        return "not-found"
    end activatetab

    -- Como activatetab, mas procura em todas as janelas (a da frente primeiro) e traz
    -- a janela da aba para a frente. Sem fallback por índice: na dúvida, não troca.
    on activateanywhere(idx, theURL)
        tell application "Safari"
            -- 1ª passada: mesma posição e URL; 2ª: só a URL.
            repeat with w in windows
                try
                    if idx ≤ (count of tabs of w) then
                        if (URL of tab idx of w) is theURL then
                            set current tab of w to tab idx of w
                            set index of w to 1
                            return "other-window-index"
                        end if
                    end if
                end try
            end repeat
            repeat with w in windows
                try
                    repeat with t in tabs of w
                        if (URL of t) is theURL then
                            set current tab of w to t
                            set index of w to 1
                            return "other-window-url"
                        end if
                    end repeat
                end try
            end repeat
        end tell
        return "not-found"
    end activateanywhere

    on openurl(theURL)
        tell application "Safari"
            if (count of windows) is 0 then
                make new document with properties {URL:theURL}
            else
                tell front window to set current tab to (make new tab with properties {URL:theURL})
            end if
        end tell
        return "ok"
    end openurl

    on currenturl()
        tell application "Safari"
            if (count of windows) is 0 then return ""
            set u to URL of current tab of front window
            if u is missing value then return ""
            return u
        end tell
    end currenturl
    """

    private static let script: NSAppleScript? = {
        let script = NSAppleScript(source: source)
        var error: NSDictionary?
        script?.compileAndReturnError(&error)
        if let error { log.error("AppleScript não compilou: \(error, privacy: .public)") }
        return script
    }()

    /// Último erro de automação (ex.: -1743 = sem permissão), para mostrar no menu.
    private(set) static var lastErrorCode: Int?

    /// Ativa a aba na janela da frente (Ctrl+Tab).
    static func activate(_ tab: TabInfo) {
        call("activatetab", Int32(tab.index + 1), tab.url)
    }

    /// Ativa a aba em qualquer janela, trazendo a janela dela para a frente (⌘T).
    static func activateAnywhere(_ tab: TabInfo) {
        call("activateanywhere", Int32(tab.index + 1), tab.url)
    }

    /// Abre a URL numa aba nova da janela da frente (ou numa janela nova).
    static func open(url: String) {
        call("openurl", url)
    }

    /// Copia para a área de transferência a URL da aba atual da janela da frente (⌘⇧C).
    /// Devolve false se não houver janela ou URL (ex.: aba vazia).
    @discardableResult
    static func copyCurrentURL() -> Bool {
        guard let url = call("currenturl"), !url.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url, forType: .string)
        if let parsed = URL(string: url) {
            pasteboard.setString(parsed.absoluteString, forType: .URL)
        }
        return true
    }

    /// Chama um handler do script com argumentos inteiros ou texto.
    @discardableResult
    private static func call(_ handler: String, _ args: Any...) -> String? {
        guard let script else { return nil }

        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: .currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setDescriptor(NSAppleEventDescriptor(string: handler), forKeyword: AEKeyword(keyASSubroutineName))
        let params = NSAppleEventDescriptor.list()
        for (i, arg) in args.enumerated() {
            switch arg {
            case let n as Int32: params.insert(NSAppleEventDescriptor(int32: n), at: i + 1)
            case let s as String: params.insert(NSAppleEventDescriptor(string: s), at: i + 1)
            default: assertionFailure("argumento não suportado: \(arg)")
            }
        }
        event.setDescriptor(params, forKeyword: AEKeyword(keyDirectObject))

        var error: NSDictionary?
        let result = script.executeAppleEvent(event, error: &error)
        if let error {
            lastErrorCode = error[NSAppleScript.errorNumber] as? Int
            log.error("\(handler, privacy: .public) falhou: \(error, privacy: .public)")
            return nil
        }
        lastErrorCode = nil
        log.debug("\(handler, privacy: .public): \(result.stringValue ?? "?", privacy: .public)")
        return result.stringValue
    }

    /// Manda um Esc para o Safari (sai da tela cheia de um vídeo).
    static func sendEscape() {
        postKey(53, flags: [])
    }

    /// Manda um ⌘T de verdade para o Safari: abre a aba nova nativa, com o foco
    /// na barra de endereço. O event tap reconhece a marca e deixa passar.
    static func sendNativeNewTab() {
        postKey(17, flags: .maskCommand)
    }

    /// Valor em `eventSourceUserData` dos eventos de teclado criados pelo app.
    static let syntheticEventMarker: Int64 = 0x5341_4D52 // "SAMR"

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
        guard let safari = NSWorkspace.shared.frontmostApplication,
              KeyboardTap.safariBundleIDs.contains(safari.bundleIdentifier ?? "")
        else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown)
            event?.flags = flags
            event?.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
            event?.postToPid(safari.processIdentifier)
        }
    }

    /// Pede (ou confere) a permissão de Automação para controlar o Safari.
    /// Só pergunta se o Safari estiver aberto, para não abri-lo à toa.
    static func automationPermission(ask: Bool) -> OSStatus? {
        guard let safari = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first else {
            return nil
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: safari.bundleIdentifier ?? "com.apple.Safari")
        guard let desc = target.aeDesc else { return nil }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
    }

    /// Tela da janela do Safari mais à frente (para centralizar o overlay nela).
    static func frontWindowScreen() -> NSScreen? {
        guard let frame = frontWindowFrame() else { return NSScreen.main }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    /// Frame (em coordenadas do AppKit) da janela mais à frente do app em primeiro plano.
    static func frontWindowFrame() -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }

        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { continue }
            // Coordenadas do CG têm origem no topo da tela principal; as do AppKit, embaixo.
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            return NSRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
        }
        return nil
    }
}
