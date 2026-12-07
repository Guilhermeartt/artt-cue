import AppKit

// Atalhos do sistema (WindowServer), API privada estável desde o macOS 10.x.
// Não grava preferência: muda só o estado da sessão, e o app devolve o estado ao sair de cena.
@_silgen_name("CGSSetSymbolicHotKeyEnabled")
private func CGSSetSymbolicHotKeyEnabled(_ hotKey: Int32, _ enabled: Bool) -> Int32
@_silgen_name("CGSIsSymbolicHotKeyEnabled")
private func CGSIsSymbolicHotKeyEnabled(_ hotKey: Int32) -> Bool

/// Enquanto o ARTT Cue está em primeiro plano, desliga atalhos do macOS que um controle
/// externo dispara sem querer. O botão giratório do controle de navegação manda ⌘Espaço ao ser
/// apertado: dentro do app isso vira "Ver tudo" em vez de abrir o Spotlight.
/// Fora do app (ou com ele fechado) o atalho volta a funcionar.
@MainActor
enum HotkeyGuard {
    /// 64 = Mostrar a busca do Spotlight (⌘Espaço).
    private static let hotKeys: [Int32] = [64]
    private static let pendingKey = "HotkeyGuard.desligadosPeloApp"
    private static var disabledByUs: [Int32] = []

    static func install() {
        // Se o app caiu com atalhos desligados por ele, devolve-os antes de tudo.
        let pending = UserDefaults.standard.array(forKey: pendingKey) as? [Int] ?? []
        for k in pending { _ = CGSSetSymbolicHotKeyEnabled(Int32(k), true) }
        UserDefaults.standard.removeObject(forKey: pendingKey)

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { disable() }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { restore() }
        }
        nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { restore() }
        }
        if NSApp.isActive { disable() }
    }

    private static func disable() {
        guard disabledByUs.isEmpty else { return }
        // Só mexe no que está ligado: um atalho que o usuário desligou no sistema continua desligado.
        disabledByUs = hotKeys.filter { CGSIsSymbolicHotKeyEnabled($0) }
        for k in disabledByUs { _ = CGSSetSymbolicHotKeyEnabled(k, false) }
        UserDefaults.standard.set(disabledByUs.map(Int.init), forKey: pendingKey)
    }

    static func restore() {
        for k in disabledByUs { _ = CGSSetSymbolicHotKeyEnabled(k, true) }
        disabledByUs = []
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }
}
