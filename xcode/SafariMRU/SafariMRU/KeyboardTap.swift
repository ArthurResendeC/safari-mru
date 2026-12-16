import AppKit
import CoreGraphics
import os.log

protocol KeyboardTapDelegate: AnyObject {
    var isSessionActive: Bool { get }
    /// Ctrl+Tab ou Ctrl+Shift+Tab. Devolve true se o evento deve ser engolido.
    func tabPressed(shift: Bool) -> Bool
    func controlReleased()
    func cancelSession()
}

/// Intercepta Ctrl+Tab no nível da sessão, só quando o Safari está em primeiro plano.
/// Precisa da permissão de Acessibilidade.
final class KeyboardTap {
    private static let log = Logger(subsystem: "SafariMRU", category: "tap")
    private static let tabKey: Int64 = 48
    private static let escapeKey: Int64 = 53
    private static let tKey: Int64 = 17
    private static let cKey: Int64 = 8
    static let safariBundleIDs: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    weak var delegate: KeyboardTapDelegate?
    /// ⌘T com o Safari em primeiro plano (`isRepeat`: tecla segurada).
    /// Devolve true se o evento deve ser engolido.
    var onCommandT: ((_ isRepeat: Bool) -> Bool)?
    /// ⌘⇧C com o Safari em primeiro plano (copiar a URL da aba atual).
    /// O evento é sempre engolido; a ação roda fora do callback do tap.
    var onCommandShiftC: (() -> Void)?
    private var tap: CFMachPort?
    private(set) var isSafariFrontmost = false

    var isRunning: Bool { tap != nil }

    init() {
        updateFrontmost(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.updateFrontmost(app) }
        }
    }

    private func updateFrontmost(_ app: NSRunningApplication?) {
        isSafariFrontmost = app.flatMap(\.bundleIdentifier).map(Self.safariBundleIDs.contains) ?? false
        if !isSafariFrontmost, delegate?.isSessionActive == true { delegate?.cancelSession() }
    }

    /// Cria o event tap. Falha (false) enquanto não houver permissão de Acessibilidade.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: keyboardTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        Self.log.info("event tap ativo")
        return true
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // O sistema desliga o tap se o callback demorar; liga de novo.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass

        case .keyDown:
            // Teclas que o próprio app mandou para o Safari (ex.: ⌘T da "Nova aba").
            if event.getIntegerValueField(.eventSourceUserData) == SafariBridge.syntheticEventMarker { return pass }
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            if key == Self.tKey,
               isSafariFrontmost,
               flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) == .maskCommand,
               delegate?.isSessionActive != true,
               let onCommandT {
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                return onCommandT(isRepeat) ? nil : pass
            }
            if key == Self.cKey,
               // Só o Safari normal: o AppleScript do ⌘⇧C fala com "Safari", não com o Technology Preview.
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Safari",
               flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) == [.maskCommand, .maskShift],
               delegate?.isSessionActive != true,
               let onCommandShiftC {
                // Só no primeiro keyDown; as repetições da tecla segurada são engolidas.
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    // AppleScript é síncrono: fora do callback, para o sistema não desligar o tap.
                    DispatchQueue.main.async(execute: onCommandShiftC)
                }
                return nil
            }
            if key == Self.tabKey,
               flags.contains(.maskControl),
               !flags.contains(.maskCommand),
               !flags.contains(.maskAlternate),
               isSafariFrontmost,
               let delegate,
               delegate.tabPressed(shift: flags.contains(.maskShift)) {
                return nil
            }
            if key == Self.escapeKey, delegate?.isSessionActive == true {
                delegate?.cancelSession()
                return nil
            }
            return pass

        case .keyUp:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            if key == Self.tabKey, delegate?.isSessionActive == true { return nil }
            return pass

        case .flagsChanged:
            if delegate?.isSessionActive == true, !event.flags.contains(.maskControl) {
                delegate?.controlReleased()
            }
            return pass

        default:
            return pass
        }
    }
}

/// Callback em C. O tap está na run loop principal, então roda na main thread.
private nonisolated func keyboardTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    nonisolated(unsafe) let event = event
    return MainActor.assumeIsolated {
        let tap = Unmanaged<KeyboardTap>.fromOpaque(refcon).takeUnretainedValue()
        return tap.handle(type: type, event: event)
    }
}
