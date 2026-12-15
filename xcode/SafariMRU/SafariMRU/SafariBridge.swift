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

    static func activate(_ tab: TabInfo) {
        guard let script else { return }

        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: .currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setDescriptor(NSAppleEventDescriptor(string: "activatetab"), forKeyword: AEKeyword(keyASSubroutineName))
        let params = NSAppleEventDescriptor.list()
        params.insert(NSAppleEventDescriptor(int32: Int32(tab.index + 1)), at: 1)
        params.insert(NSAppleEventDescriptor(string: tab.url), at: 2)
        event.setDescriptor(params, forKeyword: AEKeyword(keyDirectObject))

        var error: NSDictionary?
        let result = script.executeAppleEvent(event, error: &error)
        if let error {
            lastErrorCode = error[NSAppleScript.errorNumber] as? Int
            log.error("falha ao trocar de aba: \(error, privacy: .public)")
        } else {
            lastErrorCode = nil
            log.debug("aba ativada por \(result.stringValue ?? "?", privacy: .public)")
        }
    }

    /// Manda um Esc para o Safari (sai da tela cheia de um vídeo).
    static func sendEscape() {
        guard let safari = NSWorkspace.shared.frontmostApplication,
              KeyboardTap.safariBundleIDs.contains(safari.bundleIdentifier ?? "")
        else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: keyDown)
            event?.flags = []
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
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return NSScreen.main }

        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { continue }
            // Coordenadas do CG têm origem no topo da tela principal; as do AppKit, embaixo.
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let center = NSPoint(x: bounds.midX, y: primaryHeight - bounds.midY)
            return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        }
        return NSScreen.main
    }
}
