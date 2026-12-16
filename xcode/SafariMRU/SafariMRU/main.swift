import AppKit

// Agente de barra de menus (LSUIElement): sem Dock e sem janela principal.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.mainMenu = makeMainMenu()
    app.run()
}

/// Menu principal invisível (app .accessory não mostra barra de menus). Sem um menu
/// Editar, ⌘V/⌘C/⌘X/⌘A/⌘Z não chegam aos campos de texto da barra do ⌘T.
@MainActor
private func makeMainMenu() -> NSMenu {
    let main = NSMenu()
    let editItem = NSMenuItem()
    main.addItem(editItem)

    let edit = NSMenu(title: "Editar")
    edit.addItem(withTitle: "Desfazer", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = edit.addItem(withTitle: "Refazer", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    edit.addItem(withTitle: "Recortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Colar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Selecionar Tudo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = edit
    return main
}
