import AppKit
import IOKit
import IOKit.hid

/// Controle de navegação MINI_KEYBOARD pelo Bluetooth: tira do sistema as teclas de volume da
/// primeira roda apertada e girada, para o volume do Mac não mudar enquanto ela anda a timeline.
///
/// Pelo cabo, girar a primeira roda é uma roda de mouse, e apertar e girar manda Volume + (para a
/// direita) e Volume − (para a esquerda). Pelo Bluetooth o aparelho não tem mouse (só teclado,
/// teclas de mídia e toque): girar sem apertar não manda nada ao Mac (conferido com os relatórios
/// do aparelho), e apertar e girar manda o mesmo volume. Com a leitura direta ligada (`ControllerHID`) e o ARTT Cue na
/// frente, o app remapeia só esse aparelho, só pelo Bluetooth, Volume + → F18 e Volume − → F17
/// com o `hidutil` do macOS. Nos testes (macOS 26), o remapeamento some com as teclas de volume
/// e não entrega F18/F17 ao app; se um dia entregar, o app as engole. Não grava nada: some ao sair
/// de cena, ao fechar o app, ao reconectar o controle ou ao reiniciar o Mac. Fora do app, a roda
/// volta a mudar o volume. Pelo cabo nada muda (lá apertar e girar é que muda o volume).
@MainActor
enum ControllerRemap {
    /// kVK_F18 e kVK_F17: o que chega ao app no lugar de Volume + e Volume −.
    static let rightKey: UInt16 = 79
    static let leftKey: UInt16 = 64

    private static let matching = #"{"Product":"MINI_KEYBOARD","Transport":"Bluetooth Low Energy"}"#
    // Página 0x0C (consumo) 0xE9/0xEA = Volume + / −; página 0x07 (teclado) 0x6D/0x6C = F18 / F17.
    private static let mapping = #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0xC000000E9,"HIDKeyboardModifierMappingDst":0x70000006D},{"HIDKeyboardModifierMappingSrc":0xC000000EA,"HIDKeyboardModifierMappingDst":0x70000006C}]}"#
    private static let cleared = #"{"UserKeyMapping":[]}"#

    /// Fila serial: aplicar e desfazer chegam ao hidutil na ordem em que foram pedidos.
    private static let queue = DispatchQueue(label: "artt.cue.controle-bluetooth")
    private static var notifyPort: IONotificationPortRef?
    private static var arrivals: io_iterator_t = 0

    /// Ligado pelo AppModel enquanto a leitura direta da roda funciona.
    static var enabled = false {
        didSet {
            guard enabled != oldValue, installed else { return }
            if enabled { if NSApp.isActive { applySoon() } } else { run(cleared, note: "controle: roda Bluetooth devolvida ao volume") }
        }
    }
    private static var installed = false

    static func install() {
        // Diagnóstico: com PLAYER_SEM_REMAPEAMENTO no ambiente, o app não mexe no controle.
        if ProcessInfo.processInfo.environment["PLAYER_SEM_REMAPEAMENTO"] != nil {
            InputLog.note("controle: remapeamento desligado (PLAYER_SEM_REMAPEAMENTO)")
            return
        }
        installed = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if enabled { applySoon() } }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if enabled { run(cleared, note: "controle: roda Bluetooth devolvida ao volume") } }
        }
        nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if enabled { run(cleared, wait: true) } }
        }
        watchArrivals()
        if enabled && NSApp.isActive { applySoon() }
    }

    /// Aplica já e de novo logo depois: se outra cópia do app acabou de sair de cena, o
    /// "desfazer" dela pode chegar ao hidutil depois do nosso "aplicar".
    private static func applySoon() {
        run(mapping, note: "controle: volume da roda Bluetooth fora do sistema (Volume +/− → F18/F17)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated { if enabled && NSApp.isActive { run(mapping) } }
        }
    }

    private static func run(_ json: String, note: String? = nil, wait: Bool = false) {
        if let note { InputLog.note(note) }
        let args = ["property", "--matching", matching, "--set", json]
        let work: @Sendable () -> Void = {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() } catch {}
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// Controle religado (ou reconectado pelo Bluetooth) com o app na frente: o aparelho novo vem
    /// sem o remapeamento, então aplica de novo.
    private static func watchArrivals() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let match = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        match[kIOPropertyMatchKey] = [kIOHIDProductKey: "MINI_KEYBOARD"]
        let callback: IOServiceMatchingCallback = { _, iterator in
            var any = false
            while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s); any = true }
            guard any else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { if ControllerRemap.enabled && NSApp.isActive { ControllerRemap.applySoon() } }
            }
        }
        guard IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, match, callback, nil, &arrivals) == KERN_SUCCESS else { return }
        // Esvazia o que já existe para armar o aviso (o controle já ligado é tratado em install).
        while case let s = IOIteratorNext(arrivals), s != 0 { IOObjectRelease(s) }
    }
}
