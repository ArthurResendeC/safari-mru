import AppKit
import SwiftUI

/// Aviso curto no topo da janela do Safari (ex.: "URL copiada"), como o toast do Zen.
/// Não rouba o foco e some sozinho.
@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, symbol: String = "link", duration: TimeInterval = 1.4) {
        let panel = panel ?? makePanel()
        self.panel = panel
        let view = NSHostingView(rootView: ToastView(text: text, symbol: symbol))
        panel.contentView = view
        let size = view.fittingSize

        // Centralizado no topo da janela do Safari (ou da tela, sem janela).
        let anchor = SafariBridge.frontWindowFrame() ?? NSScreen.main?.visibleFrame ?? .zero
        panel.setFrame(
            NSRect(x: anchor.midX - size.width / 2, y: anchor.maxY - size.height - 64,
                   width: size.width, height: size.height),
            display: true
        )
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated { panel.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        return panel
    }
}

private struct ToastView: View {
    let text: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(8) // espaço para a sombra
    }
}
