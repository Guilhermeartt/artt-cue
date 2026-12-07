import AppKit

/// Diagnóstico de controles externos: com `--registrar-entrada <arquivo>` (ou a variável de
/// ambiente `PLAYER_REGISTRAR_ENTRADA=<arquivo>`, que permite abrir um projeto junto, ou a
/// preferência `registrarEntrada`, que sobrevive a "Fechar e reabrir" dos Ajustes), anota
/// cada evento de teclado, rolagem, gesto, clique e tecla de mídia que chega ao app (sem alterar
/// nenhum) e o que o app fez com eles (linhas "controle: …").
/// Serve para descobrir o que um controle Bluetooth manda antes de mapeá-lo.
enum InputLog {
    private static var monitor: Any?
    private static var handle: FileHandle?
    private static let t0 = Date()

    static func startIfRequested() {
        let args = CommandLine.arguments
        let path: String
        if let i = args.firstIndex(of: "--registrar-entrada"), i + 1 < args.count {
            path = args[i + 1]
        } else if let env = ProcessInfo.processInfo.environment["PLAYER_REGISTRAR_ENTRADA"], !env.isEmpty {
            path = env
        } else if let pref = UserDefaults.standard.string(forKey: "registrarEntrada"), !pref.isEmpty {
            path = pref
        } else { return }
        let url = URL(fileURLWithPath: path)
        // Acrescenta ao arquivo que já existe (o app pode ser reaberto no meio de um teste).
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        write("início do registro" + " (\(Date().formatted(date: .omitted, time: .standard)), época \(String(format: "%.3f", t0.timeIntervalSince1970)))")
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .scrollWheel, .systemDefined,
                                          .magnify, .swipe, .rotate, .smartMagnify, .gesture, .beginGesture, .endGesture,
                                          .pressure, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                          .tabletPoint, .tabletProximity, .directTouch,
                                          .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                          .rightMouseDown, .rightMouseUp, .mouseMoved]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            // Movimento comum do mouse encheria o registro: só entra o que vem de mesa
            // digitalizadora ou toque (controles Bluetooth que imitam um dedo na tela).
            if event.type == .mouseMoved, event.subtype == .mouseEvent { return event }
            write(describe(event))
            return event
        }
    }

    /// Anota uma linha avulsa (valores do controle, ação feita), só com o registro ligado.
    static func note(_ s: String) {
        guard handle != nil else { return }
        write(s)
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
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved:
            let names: [NSEvent.EventType: String] = [.leftMouseDown: "clique↓", .leftMouseUp: "clique↑", .leftMouseDragged: "arrasto",
                                                      .rightMouseDown: "direito↓", .rightMouseUp: "direito↑", .otherMouseDown: "outro↓",
                                                      .otherMouseUp: "outro↑", .otherMouseDragged: "outro arrasto", .mouseMoved: "movimento"]
            let sub: String
            switch e.subtype {
            case .tabletPoint: sub = String(format: "mesa dispositivo=%lu abs=(%ld,%ld) pressão=%.2f", e.deviceID, e.absoluteX, e.absoluteY, e.pressure)
            case .tabletProximity: sub = "proximidade"
            case .touch: sub = "toque"
            default: sub = "mouse"
            }
            return String(format: "%@ %@ em=(%.0f,%.0f) dx=%.1f dy=%.1f cliques=%ld mods=%@",
                          names[e.type] ?? "mouse", sub, e.locationInWindow.x, e.locationInWindow.y, e.deltaX, e.deltaY, e.clickCount, ms)
        case .tabletPoint:
            return String(format: "mesa ponto dispositivo=%lu abs=(%ld,%ld) pressão=%.2f", e.deviceID, e.absoluteX, e.absoluteY, e.pressure)
        case .tabletProximity:
            return "mesa proximidade dispositivo=\(e.deviceID) entrando=\(e.isEnteringProximity) fornecedor=\(e.vendorID)"
        default: return "evento tipo=\(e.type.rawValue) subtipo=\(e.subtype.rawValue) mods=\(ms)"
        }
    }
}
