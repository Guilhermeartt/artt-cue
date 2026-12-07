import AppKit
import IOKit.hid

/// Lê a primeira roda do controle MINI_KEYBOARD, apertada e girada, direto do aparelho quando ele
/// está no Bluetooth.
///
/// Pelo Bluetooth o aparelho não tem mouse: girar essa roda sem apertar não manda nada ao Mac, e
/// apertar e girar manda Volume + (direita) e Volume − (esquerda). O remapeamento do macOS (`ControllerRemap`) tira essas teclas do sistema, para o
/// volume do Mac não mudar, mas não as entrega ao app como outra tecla. Por isso o app lê os
/// cliques no próprio aparelho. O macOS só deixa ler um aparelho que também é teclado com a
/// permissão Monitoramento de Entrada; o código lê só os valores de volume desse controle.
@MainActor
final class ControllerHID {
    static let shared = ControllerHID()

    /// Um clique da roda: `right` = para a direita (Volume +).
    var onClick: ((_ right: Bool) -> Void)?

    private var manager: IOHIDManager?
    var isRunning: Bool { manager != nil }
    /// Uma tecla de volume pode chegar por dois elementos (a tecla e a lista); conta uma vez.
    private var lastClick: (right: Bool, time: TimeInterval) = (false, -1)

    static var granted: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    static var denied: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeDenied }
    /// Mostra o pedido do macOS (só na primeira vez); devolve se a permissão já vale.
    static func requestAccess() -> Bool { IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    @discardableResult
    func start() -> Bool {
        if manager != nil { return true }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // O IOHIDManager ignora "Product" no filtro (testado no macOS 26): filtra por fabricante,
        // modelo e transporte, e o nome é conferido a cada clique (controllerValueCallback).
        let device: [String: Any] = [kIOHIDVendorIDKey: 0x05AC, kIOHIDProductIDKey: 0x022C,
                                     kIOHIDTransportKey: "Bluetooth Low Energy"]
        IOHIDManagerSetDeviceMatching(m, device as CFDictionary)
        IOHIDManagerSetInputValueMatching(m, [kIOHIDElementUsagePageKey: 0x0C] as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(m, controllerValueCallback, nil)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        InputLog.note("controle: leitura direta do Bluetooth → " + (r == kIOReturnSuccess ? "ok" : String(format: "erro 0x%08x", r)))
        guard r == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return false
        }
        manager = m
        return true
    }

    func stop() {
        guard let m = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
    }

    fileprivate func handle(usage: UInt32, value: Int) {
        InputLog.note("hid consumo uso=0x\(String(usage, radix: 16)) valor=\(value)")
        // Elemento por tecla (valor 1 ao apertar) ou elemento de lista (valor = a tecla apertada).
        let key: UInt32
        if usage == 0xE9 || usage == 0xEA { guard value != 0 else { return }; key = usage }
        else if value == 0xE9 || value == 0xEA { key = UInt32(value) }
        else { return }
        let right = key == 0xE9, now = ProcessInfo.processInfo.systemUptime
        if lastClick.right == right && now - lastClick.time < 0.004 { return }
        lastClick = (right, now)
        onClick?(right)
    }
}

private func controllerValueCallback(_ context: UnsafeMutableRawPointer?, _ result: IOReturn,
                                     _ sender: UnsafeMutableRawPointer?, _ value: IOHIDValue) {
    let element = IOHIDValueGetElement(value)
    guard IOHIDElementGetUsagePage(element) == 0x0C else { return }
    // Só o MINI_KEYBOARD (que no Bluetooth usa o código de um teclado da Apple).
    let device = IOHIDElementGetDevice(element)
    guard IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String == "MINI_KEYBOARD" else { return }
    let usage = IOHIDElementGetUsage(element)
    let v = IOHIDValueGetIntegerValue(value)
    // Agendado no laço principal: já está na thread principal.
    MainActor.assumeIsolated { ControllerHID.shared.handle(usage: usage, value: v) }
}
