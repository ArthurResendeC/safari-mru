import AppKit
import ApplicationServices
import SafariServices
import ServiceManagement
import UniformTypeIdentifiers

let extensionBundleIdentifier = "br.com.arthurresende.SafariMRU.Extension"

/// Agente de barra de menus: event tap + servidor local + overlay nativo.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = TabStore()
    private let tap = KeyboardTap()
    private let overlay = OverlayController()
    private lazy var switcher = Switcher(store: store, overlay: overlay)
    private lazy var server = StateServer(store: store)
    private let history = SafariHistory()
    private lazy var commandBar = CommandBarController(store: store, activator: TabActivator(store: store), history: history)

    private var statusItem: NSStatusItem?
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        tap.delegate = switcher
        tap.onCommandT = { [weak self] isRepeat in
            self?.commandBar.handleCommandT(isRepeat: isRepeat) ?? false
        }
        tap.onCommandShiftC = {
            if SafariBridge.copyCurrentURL() {
                Toast.show("URL copiada")
            } else {
                NSSound.beep()
            }
        }
        server.start()
        setUpStatusItem()
        startTapWhenTrusted()
        // Pede a permissão de Automação já, se o Safari estiver aberto,
        // para o primeiro Ctrl+Tab não falhar.
        _ = SafariBridge.automationPermission(ask: true)
    }

    // MARK: - Acessibilidade

    private func startTapWhenTrusted() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options), tap.start() { return }

        // Sem permissão ainda: tenta de novo até o usuário liberar em Ajustes.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                if AXIsProcessTrusted(), self.tap.start() {
                    timer.invalidate()
                    self.permissionTimer = nil
                }
            }
        }
    }

    // MARK: - Menu

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "SafariMRU")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(info(tap.isRunning ? "✓ Acessibilidade liberada" : "✗ Falta permissão de Acessibilidade"))
        menu.addItem(info(automationStatus()))
        menu.addItem(info(extensionStatus()))
        let historyOK = history.check() == .ok
        menu.addItem(info(historyOK ? "✓ Histórico do Safari no ⌘T" : "✗ ⌘T sem histórico (falta Acesso Total ao Disco)"))
        menu.addItem(.separator())

        if !tap.isRunning {
            menu.addItem(action("Abrir ajustes de Acessibilidade…", #selector(openAccessibilitySettings)))
        }
        menu.addItem(action("Abrir ajustes de Automação…", #selector(openAutomationSettings)))
        if !historyOK {
            menu.addItem(action("Abrir ajustes de Acesso Total ao Disco…", #selector(openFullDiskAccessSettings)))
        }
        menu.addItem(action("Ajustes da extensão no Safari…", #selector(openExtensionSettings)))
        menu.addItem(action("Editar comandos do ⌘T…", #selector(openCommandConfig)))

        let login = action("Abrir ao iniciar sessão", #selector(toggleLoginItem))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Sair do SafariMRU", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func automationStatus() -> String {
        if SafariBridge.lastErrorCode == -1743 { return "✗ Sem permissão para controlar o Safari" }
        switch SafariBridge.automationPermission(ask: false) {
        case noErr: return "✓ Automação do Safari liberada"
        case OSStatus(errAEEventNotPermitted): return "✗ Sem permissão para controlar o Safari"
        case nil: return "Automação: abra o Safari para conferir"
        default: return "Automação: ainda não perguntado"
        }
    }

    private func extensionStatus() -> String {
        guard let date = store.lastUpdate else { return "Extensão: sem dados ainda (troque de aba)" }
        let tabs = store.state?.windows.reduce(0) { $0 + $1.tabs.count } ?? 0
        let ago = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
        return "Extensão: \(tabs) abas, \(store.thumbs.count) miniaturas (\(ago))"
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    @objc private func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    @objc private func openExtensionSettings() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: extensionBundleIdentifier) { _ in }
    }

    @objc private func openCommandConfig() {
        CommandConfig.ensureFile()
        // Abre no editor de texto padrão (o .json pode estar associado a outro app).
        let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
        if let editor {
            NSWorkspace.shared.open([CommandConfig.fileURL], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(CommandConfig.fileURL)
        }
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
