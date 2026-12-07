import AppKit

/// Diagnóstico de controles externos: com `--registrar-entrada <arquivo>`, anota cada evento
/// de teclado, rolagem, gesto e tecla de mídia que chega ao app (sem alterar nenhum).
/// Serve para descobrir o que um controle Bluetooth manda antes de mapeá-lo.
enum InputLog {
    private static var monitor: Any?
    private static var handle: FileHandle?
    private static let t0 = Date()

    static func startIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--registrar-entrada"), i + 1 < args.count else { return }
        let url = URL(fileURLWithPath: args[i + 1])
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        write("início do registro")
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .scrollWheel, .systemDefined,
                                          .magnify, .swipe, .rotate, .smartMagnify, .gesture, .beginGesture, .endGesture,
                                          .pressure, .otherMouseDown, .otherMouseUp, .tabletPoint, .tabletProximity,
                                          .leftMouseDown, .rightMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            write(describe(event))
            return event
        }
    }

    private static func write(_ s: String) {
        let line = String(format: "%8.3f  ", Date().timeIntervalSince(t0)) + s + "\n"
        handle?.write(line.data(using: .utf8)!)
    }

    private static func describe(_ e: NSEvent) -> String {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m: [String] = []
        if mods.contains(.command) { m.append("⌘") }
        if mods.contains(.option) { m.append("⌥") }
        if mods.contains(.control) { m.append("⌃") }
        if mods.contains(.shift) { m.append("⇧") }
        if mods.contains(.function) { m.append("fn") }
        let ms = m.joined()
        switch e.type {
        case .keyDown, .keyUp:
            let ch = (e.charactersIgnoringModifiers ?? "").unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: ",")
            return "\(e.type == .keyDown ? "tecla↓" : "tecla↑") código=\(e.keyCode) chars=\(ch) mods=\(ms) repete=\(e.isARepeat)"
        case .flagsChanged:
            return "modificadores código=\(e.keyCode) mods=\(ms)"
        case .scrollWheel:
            return String(format: "rolagem dx=%.2f dy=%.2f preciso=%d fase=%lu momento=%lu mods=%@",
                          e.scrollingDeltaX, e.scrollingDeltaY, e.hasPreciseScrollingDeltas ? 1 : 0,
                          e.phase.rawValue, e.momentumPhase.rawValue, ms)
        case .systemDefined:
            // Teclas de mídia: subtipo 8; data1 = (tecla << 16) | (estado << 8)
            let key = (e.data1 & 0xFFFF0000) >> 16, state = (e.data1 & 0xFF00) >> 8
            return "sistema subtipo=\(e.subtype.rawValue) tecla=\(key) estado=\(state == 0xA ? "↓" : state == 0xB ? "↑" : String(state)) data1=\(e.data1)"
        case .magnify: return String(format: "pinça %.3f", e.magnification)
        case .swipe: return String(format: "deslize dx=%.2f dy=%.2f", e.deltaX, e.deltaY)
        case .rotate: return String(format: "rotação %.2f", e.rotation)
        default: return "evento tipo=\(e.type.rawValue) mods=\(ms)"
        }
    }
}
