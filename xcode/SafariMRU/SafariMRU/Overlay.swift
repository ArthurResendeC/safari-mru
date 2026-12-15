import AppKit
import Observation
import SwiftUI

private enum Metrics {
    static let cardWidth: CGFloat = 250
    static let cardSpacing: CGFloat = 4
    static let thumbHeight: CGFloat = 156
    static let infoHeight: CGFloat = 48
    static let panelPadding: CGFloat = 16
    static let panelRadius: CGFloat = 20
    static let screenMargin: CGFloat = 80
}

@Observable
final class OverlayModel {
    var tabs: [TabInfo] = []
    var thumbs: [Int: NSImage] = [:]
    var selected = 0
    /// Primeira aba visível quando não cabem todas na tela.
    var firstVisible = 0
    var maxVisible = 5

    var visible: ArraySlice<TabInfo> {
        let end = min(tabs.count, firstVisible + maxVisible)
        return tabs[firstVisible..<end]
    }

    /// Rola a janela de cards para manter o selecionado visível.
    func reveal() {
        if selected < firstVisible {
            firstVisible = selected
        } else if selected >= firstVisible + maxVisible {
            firstVisible = selected - maxVisible + 1
        }
        firstVisible = max(0, min(firstVisible, max(0, tabs.count - maxVisible)))
    }
}

/// Painel flutuante que não rouba o foco do Safari.
final class OverlayController {
    var onPick: ((Int) -> Void)?

    private let model = OverlayModel()
    private lazy var panel: NSPanel = makePanel()

    func show(tabs: [TabInfo], thumbs: [Int: NSImage], selected: Int) {
        let screen = SafariBridge.frontWindowScreen() ?? NSScreen.main
        let available = (screen?.visibleFrame.width ?? 1440) - Metrics.screenMargin - Metrics.panelPadding * 2
        model.maxVisible = max(1, Int((available + Metrics.cardSpacing) / (Metrics.cardWidth + Metrics.cardSpacing)))
        model.tabs = tabs
        model.thumbs = thumbs
        model.selected = selected
        model.firstVisible = 0
        model.reveal()

        let count = CGFloat(min(tabs.count, model.maxVisible))
        let size = NSSize(
            width: count * Metrics.cardWidth + (count - 1) * Metrics.cardSpacing + Metrics.panelPadding * 2,
            height: Metrics.thumbHeight + Metrics.infoHeight + 12 + Metrics.panelPadding * 2
        )
        let frame = screen?.visibleFrame ?? .zero
        panel.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
            display: true
        )
        panel.orderFrontRegardless()
    }

    func select(_ index: Int) {
        model.selected = index
        model.reveal()
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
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
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: OverlayView(model: model) { [weak self] id in
            self?.onPick?(id)
        })
        return panel
    }
}

// MARK: - SwiftUI

private struct OverlayView: View {
    let model: OverlayModel
    let onPick: (Int) -> Void

    var body: some View {
        HStack(spacing: Metrics.cardSpacing) {
            ForEach(Array(model.visible.enumerated()), id: \.element.id) { offset, tab in
                CardView(
                    tab: tab,
                    thumb: model.thumbs[tab.id],
                    selected: model.firstVisible + offset == model.selected
                )
                .onTapGesture { onPick(tab.id) }
            }
        }
        .padding(Metrics.panelPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffect(cornerRadius: Metrics.panelRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        )
    }
}

private struct CardView: View {
    let tab: TabInfo
    let thumb: NSImage?
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(0.06))
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: Metrics.cardWidth - 24, height: Metrics.thumbHeight, alignment: .top)
                        .clipped()
                } else {
                    LetterIcon(tab: tab, size: 40)
                }
            }
            .frame(height: Metrics.thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(0.1), lineWidth: 1)
            )

            HStack(spacing: 10) {
                LetterIcon(tab: tab, size: 18)
                Text(tab.title)
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 4)
            .frame(height: Metrics.infoHeight)
        }
        .padding([.top, .horizontal], 12)
        .frame(width: Metrics.cardWidth)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.white.opacity(selected ? 0.13 : 0))
        )
        .contentShape(Rectangle())
    }
}

/// Inicial do domínio (ou do título) num quadradinho, no lugar do favicon.
struct LetterIcon: View {
    let url: String
    let title: String
    let size: CGFloat

    init(tab: TabInfo, size: CGFloat) {
        self.init(url: tab.url, title: tab.title, size: size)
    }

    init(url: String, title: String = "", size: CGFloat) {
        self.url = url
        self.title = title
        self.size = size
    }

    private var letter: String {
        let host = URL(string: url)?.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
        return String((host.first ?? title.first ?? "•")).uppercased()
    }

    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.22).fill(.white.opacity(0.16)))
    }
}

/// Fundo com blur do que está atrás da janela (material de HUD).
struct VisualEffect: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.mask(radius: cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
