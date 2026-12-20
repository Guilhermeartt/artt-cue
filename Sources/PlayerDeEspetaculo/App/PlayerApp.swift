import SwiftUI
import AppKit
import PlayerCore
import AVFoundation
import CoreAudio
import AudioToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Teste das teclas: não toma a frente da tela nem mexe nos atalhos do macOS.
        if ProcessInfo.processInfo.environment["PLAYER_TESTE_ZOOM"] != nil {
            pendingURLs += CommandLine.arguments.dropFirst().filter { $0.hasSuffix(".espetaculo") }.map { URL(fileURLWithPath: $0) }
            openPendingSoon()
            return
        }
        #endif
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        InputLog.startIfRequested()
        captureIfRequested()
        dragTestIfRequested()
        ambientTestIfRequested()
        if let i = CommandLine.arguments.firstIndex(of: "--teste-spotify"), i + 1 < CommandLine.arguments.count {
            dragLogPath = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    dragLog("Spotify aberto: \(AmbientSwitch.spotifyRunning)")
                    // Ciclo de verdade, quase inaudível: Spotify a 4%, ARTT Cue mudo. Só se ele estiver parado.
                    guard let model = self.model else { exit(1) }
                    let sw = model.ambient
                    sw.persist = false
                    sw.testFull = 0.04
                    sw.log = { if !$0.hasPrefix("x=") { dragLog($0) } }
                    sw.say = { dragLog("aviso: \($0)") }
                    model.engine.engine.mainMixerNode.outputVolume = 0
                    sw.setSource(.spotify)
                    sw.seconds = 2
                    @MainActor func note(_ w: String) {
                        sw.readSpotify { st, v in
                            dragLog(String(format: "%@: x=%.2f · espetáculo %@ em %.2f s · Spotify %@, volume %@", w, sw.x,
                                           model.isPlaying ? "TOCANDO" : "PAUSADO", model.project.seconds(model.engine.position), st, v)
                                    + " · \(model.transport) · motor \(model.engine.isRunning ? "rodando" : "PARADO") · retomar \(sw.showPausedBySwitch)"
                                    + (model.message.map { " · mensagem: \($0)" } ?? ""))
                        }
                    }
                    func at(_ t: Double, _ body: @escaping @MainActor () -> Void) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { body() } }
                    }
                    sw.readSpotify { st, v in
                        dragLog("antes: Spotify \(st), volume \(v)")
                        guard st.contains("paused") || st.contains("stopped") || st.contains("kPSp") || st.contains("kPSS") else {
                            dragLog("o Spotify não está parado: teste não roda"); dragLog("fim"); exit(0)
                        }
                        model.seek(toSeconds: 30)
                        model.play()
                        dragLog("play pedido: tocando \(model.isPlaying) · \(model.transport) · clipes \(model.project.clips.count) · mídias pendentes \(model.mediaIssues.count) \(model.message ?? "")")
                        at(2.5) { note("antes do clique") }
                        at(3) { dragLog(String(format: "clique em %.2f s", model.project.seconds(model.engine.position))); sw.toggle() }
                        at(4.5) { note("no meio da ida") }
                        at(8) { note("no ambiente") }
                        at(9) { sw.toggle() }
                        at(10) { note("no meio da volta") }
                        at(13) { note("de volta") }
                        // 2: o operador toca e pausa com o ambiente no ar. 3: o espetáculo já estava parado.
                        at(13.5) { dragLog("— 2: play e pausa com o ambiente no ar"); sw.toggle() }
                        at(17) { model.togglePlay() }
                        at(17.5) { model.togglePlay() }
                        at(18) { note("2 no ambiente"); sw.toggle() }
                        at(21) { note("2 de volta") }
                        at(21.5) { dragLog("— 3: espetáculo parado antes da chave"); model.pause() }
                        at(22) { sw.toggle() }
                        at(25.5) { note("3 no ambiente"); sw.toggle() }
                        at(28.5) { note("3 de volta") }
                        at(29.5) { dragLog("fim"); exit(0) }
                    }
                }
            }
        }
        MainActor.assumeIsolated {
            HotkeyGuard.install()
            ControllerRemap.install()
        }
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && ($0.hasSuffix(".espetaculo") || $0.hasSuffix(".sesx")) }
        pendingURLs += args.map { URL(fileURLWithPath: $0) }
        openPendingSoon()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs += urls
        openPendingSoon()
    }

    /// Espera a janela e o modelo existirem antes de abrir.
    private func openPendingSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let model = self.model else { self.openPendingSoon(); return }
            let urls = self.pendingURLs
            self.pendingURLs.removeAll()
            MainActor.assumeIsolated { if let u = urls.last, model.confirmDiscard() { model.open(url: u) } }
            #if DEBUG
            if let v = ProcessInfo.processInfo.environment["PLAYER_TESTE_MARCA"], let secs = Double(v) {
                // Mostra a marca de soltar no tempo dado, para conferir o desenho numa captura.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated {
                        guard let t = model.timeline else { return }
                        t.showDropMarker(at: NSPoint(x: t.x(secs), y: t.laneTop(0) + 40))
                    }
                }
            }
            if !urls.isEmpty, ProcessInfo.processInfo.environment["PLAYER_TESTE_ZOOM"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { model.selfTestZoomKeys() } }
            }
            if !urls.isEmpty, ProcessInfo.processInfo.environment["PLAYER_TESTE_MENUS"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { model.timeline?.selfTestNotesMenus().forEach { print($0) } }
                    fflush(stdout)
                }
            }
            #endif
        }
    }

    /// Diagnóstico: `--capturar-janela <arquivo.png>` grava a janela como o app a desenha
    /// (sem a permissão de Gravação de Tela) e encerra. Serve para ver a interface noutro Mac.
    private func captureIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--capturar-janela"), i + 1 < args.count else { return }
        let url = URL(fileURLWithPath: args[i + 1])
        if let k = args.firstIndex(of: "--chave-aos"), k + 1 < args.count, let when = Double(args[k + 1]) {
            // Vira a chave para a captura (lendo o cabo virtual, mixer mudo, nada gravado nas preferências).
            DispatchQueue.main.asyncAfter(deadline: .now() + when) { MainActor.assumeIsolated {
                guard let sw = self.model?.ambient else { return }
                sw.persist = false
                self.model?.engine.engine.mainMixerNode.outputVolume = 0
                if let d = AudioDevices.inputs().first(where: { AudioDevices.isVirtual($0.id) }) { sw.setSource(.input(uid: d.uid)) }
                sw.seconds = 2
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { sw.toggle() } }
            } }
        }
        if args.contains("--rajada") {
            // Vários quadros da faixa durante o deslizar: <arquivo>.0.png, .1.png…
            func shoot(_ n: Int) {
                guard n < 14 else { exit(0) }
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let v = w.contentView {
                    let top = NSRect(x: 0, y: v.isFlipped ? 0 : v.bounds.height - 70, width: v.bounds.width, height: 70)
                    if let rep = v.bitmapImageRepForCachingDisplay(in: top) {
                        v.cacheDisplay(in: top, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: url.appendingPathExtension("\(n).png"))
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { shoot(n + 1) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.65) { shoot(0) }
        }
        if args.contains("--abrir-canais") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated {
                guard let sw = self.model?.ambient else { return }
                sw.persist = false // a captura mostra a tela com o cabo virtual, sem gravar essa escolha
                if let d = AudioDevices.inputs().first(where: { AudioDevices.isVirtual($0.id) }) { sw.setSource(.input(uid: d.uid)) }
                sw.showSettings = true
            } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
               let v = (w.attachedSheet ?? w).contentView?.superview ?? (w.attachedSheet ?? w).contentView,
               let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
            exit(0)
        }
    }

    /// Diagnóstico: `--teste-arraste <log>` simula, dentro do próprio app, o começo de um arraste
    /// da 2ª linha da lista e registra se o arraste começou e o que foi para a área de arraste.
    private func dragTestIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--teste-arraste"), i + 1 < args.count else { return }
        dragLogPath = args[i + 1]
        dragLog("inicio macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            func find(_ v: NSView) -> NSTableView? {
                if let t = v as? NSTableView, t.numberOfRows > 2 { return t }
                for sub in v.subviews { if let t = find(sub) { return t } }
                return nil
            }
            let wins = NSApp.windows.filter { $0.contentView != nil }
            dragLog("janelas \(NSApp.windows.map { "\(type(of: $0)) vis=\($0.isVisible) cv=\($0.contentView != nil)" }) ativo=\(NSApp.isActive)")
            guard let (w, t) = wins.lazy.compactMap({ w in find(w.contentView!.superview ?? w.contentView!).map { (w, $0) } }).first
            else { dragLog("sem tabela"); exit(1) }
            dragLog("tabela \(type(of: t)) linhas \(t.numberOfRows) tipos registrados \(t.registeredDraggedTypes.map(\.rawValue))")
            let r = t.convert(t.rect(ofRow: 1), to: nil)
            var pt = NSPoint(x: r.midX, y: r.midY)
            var ts = ProcessInfo.processInfo.systemUptime
            func post(_ type: NSEvent.EventType) {
                if let e = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ts, windowNumber: w.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                    NSApp.postEvent(e, atStart: false)
                }
                ts += 0.03
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                let pb = NSPasteboard(name: .drag)
                dragLog("area de arraste: tipos \(pb.types?.map(\.rawValue) ?? []) texto \(pb.string(forType: .string) ?? "nil")")
                let m = self.model
                let name = m?.timeline?.songID(in: pb).flatMap { m?.project.song($0)?.name }
                dragLog("timeline entende: \(name ?? "NADA") (esperado: \(m.map { $0.project.songs[1].name } ?? "?"))")
                exit(0)
            }
            post(.leftMouseDown)
            for _ in 0..<14 { pt.x += 14; post(.leftMouseDragged) }
            dragLog("eventos enviados")
        }
    }

    /// Autoteste do canal secundário: `--teste-canal <log>`. Sem som na saída (o mixer fica mudo):
    /// o app toca um tom dentro do aparelho virtual (BlackHole), lê esse tom pela entrada, vira a
    /// chave para o ambiente e de volta, e registra o que cada canal mandou para a saída.
    private var toneEngine: AVAudioEngine?

    private func ambientTestIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--teste-canal"), i + 1 < args.count else { return }
        dragLogPath = args[i + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            MainActor.assumeIsolated {
                guard let model = self.model else { exit(1) }
                let sw = model.ambient
                sw.persist = false
                sw.log = { if !$0.hasPrefix("x=") { dragLog($0) } }
                model.engine.engine.mainMixerNode.outputVolume = 0 // teste em silêncio
                let cable = AudioDevices.inputs().first(where: { AudioDevices.isVirtual($0.id) && $0.name.contains("BlackHole") })
                // Sem cabo virtual, o teste lê uma entrada física (microfone): confere só a leitura e a chave.
                guard let dev = cable ?? AudioDevices.inputs().first(where: { !AudioDevices.isVirtual($0.id) && !$0.name.contains("iPhone") && $0.name.lowercased().contains("micro") })
                        else { dragLog("sem entrada de áudio: teste não rodou"); exit(2) }
                dragLog("macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · entrada \(dev.name) · saída do espetáculo \(model.outputs.first { $0.id == model.outputID }?.name ?? "?")")
                if cable == nil { dragLog("sem cabo virtual: lendo \(dev.name), sem tom e sem roteamento") }
                // Tom de 440 Hz tocado direto no aparelho virtual (faz o papel do navegador).
                let tone = AVAudioEngine()
                let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
                var phase = 0.0
                let src = AVAudioSourceNode(format: fmt) { _, _, n, abl -> OSStatus in
                    let b = UnsafeMutableAudioBufferListPointer(abl)
                    for k in 0..<Int(n) {
                        let v = Float(sin(phase)) * 0.25
                        phase += 2 * .pi * 440 / 48_000
                        for ch in b { ch.mData!.assumingMemoryBound(to: Float.self)[k] = v }
                    }
                    return noErr
                }
                tone.attach(src)
                tone.connect(src, to: tone.mainMixerNode, format: fmt)
                var id = dev.id
                let st = AudioUnitSetProperty(tone.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
                if cable != nil {
                    do { try tone.start() } catch { dragLog("tom não começou: \(error)"); exit(3) }
                    self.toneEngine = tone
                    dragLog("tom de 440 Hz (pico 0,25) tocando em \(dev.name) (st \(st))")
                }
                sw.seconds = 1
                sw.setSource(.input(uid: dev.uid))
                model.play()

                @MainActor func report(_ what: String) {
                    let pk = model.engine.takeChannelPeaks()
                    dragLog(String(format: "   espetáculo %@ em %.2f s", model.isPlaying ? "TOCANDO" : "PAUSADO", model.project.seconds(model.engine.position)))
                    dragLog(String(format: "%@: chave x=%.2f · espetáculo→saída %.3f · ambiente→saída %.3f · chegando %.3f · fila %d · faltas %d · %@",
                                   what, sw.x, pk.show, pk.aux, sw.inputPeak, sw.capture.ring.available,
                                   sw.capture.ring.underruns.load(ordering: .relaxed), sw.problem ?? "pronto"))
                }
                func at(_ t: Double, _ body: @escaping @MainActor () -> Void) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { body() } }
                }
                // Espera a permissão de Microfone (pode aparecer o pedido do macOS) por até 60 s.
                var waited = 0.0
                @MainActor func begin() {
                    guard sw.capture.isRunning else {
                        waited += 1
                        if waited == 1 { dragLog("aguardando a leitura da entrada (\(sw.problem ?? "pedido de permissão de Microfone?"))") }
                        if waited > 60 { dragLog("a entrada não ligou: \(sw.problem ?? "sem resposta")"); exit(4) }
                        at(1) { begin() }
                        return
                    }
                    at(1.0) { _ = model.engine.takeChannelPeaks() }
                    at(2.0) { report("1 chave no espetáculo, espetáculo tocando") }
                    at(2.1) { sw.toggle() }
                    at(2.6) { report("2 no meio da transição") }
                    at(3.4) { _ = model.engine.takeChannelPeaks() }
                    at(4.4) { report("3 chave no ambiente") }
                    at(4.5) { sw.level = 0.5 }
                    at(4.8) { _ = model.engine.takeChannelPeaks() }
                    at(5.6) { report("4 ambiente com volume 50%") ; sw.level = 1 }
                    at(5.7) { sw.toggle() }
                    at(7.0) { _ = model.engine.takeChannelPeaks() }
                    at(8.0) { report("5 de volta ao espetáculo") }
                    // Som do Mac para o cabo virtual: a saída do espetáculo tem de continuar a mesma e tocando.
                    if cable != nil { at(8.2) {
                        let before = model.engine.currentOutputDevice()
                        sw.routeSystem(true)
                        dragLog("7 som do Mac mandado para o cabo: saída do Mac = \(sw.systemOutputName) · roteado \(sw.systemRouted)")
                        at(2.0) {
                            _ = model.engine.takeChannelPeaks()
                            at(1.0) {
                                let same = model.engine.currentOutputDevice() == before
                                report("8 com o som do Mac no cabo (saída do espetáculo \(same ? "igual" : "MUDOU") · motor \(model.engine.isRunning ? "rodando" : "PARADO") · \(model.isPlaying ? "tocando" : "PAUSADO"))")
                                sw.routeSystem(false)
                                dragLog("9 som do Mac devolvido: saída do Mac = \(sw.systemOutputName)")
                            }
                        }
                    } }
                    at(12.5) { _ = model.engine.takeChannelPeaks() }
                    at(13.5) {
                        report("10 depois de devolver (saída do espetáculo \(model.outputs.first { $0.id == model.engine.currentOutputDevice() }?.name ?? "?") · \(model.isPlaying ? "tocando" : "PAUSADO"))")
                    }
                    for k in 0..<4 { at(15 + Double(k) * 5) { report("6 fila ao longo do tempo (\(15 + k * 5) s)") } }
                    at(36) { dragLog("fim"); exit(0) }
                }
                begin()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        return MainActor.assumeIsolated { model.confirmDiscard() } ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            model?.ambient.settleOnQuit()
            model?.ambient.releaseRoutingOnQuit()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage(DashboardPrefs.panel) private var panelOn = true
    @AppStorage(DashboardPrefs.current) private var showCurrent = true
    @AppStorage(DashboardPrefs.next) private var showNext = true
    @AppStorage(DashboardPrefs.show) private var showShow = true
    @AppStorage(DashboardPrefs.notes) private var showNotesCard = true

    var body: some Scene {
        Window("ARTT Cue", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 1100, minHeight: 620)
                .preferredColorScheme(.dark)
                .onAppear { delegate.model = model }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Novo projeto") { model.newProject() }.keyboardShortcut("n")
                Button("Abrir projeto…") { model.openProject() }.keyboardShortcut("o")
                // As ações rodam depois que o menu fecha: mudada dentro da própria ação, a lista
                // não se refazia (ao limpar, o menu seguia mostrando os itens).
                // Vazio, fica só "Limpar menu" apagado, como no macOS.
                Menu("Abrir recente") {
                    let titles = RecentProjects.titles(model.recentProjects)
                    ForEach(Array(model.recentProjects.enumerated()), id: \.element) { i, path in
                        Button(titles[i]) { Task { @MainActor in model.openRecent(path) } }
                    }
                    Divider()
                    Button("Limpar menu") { Task { @MainActor in model.clearRecentProjects() } }
                        .disabled(model.recentProjects.isEmpty)
                }
                Divider()
                Button("Importar sessão do Audition…") { model.importSession() }.keyboardShortcut("i")
                Button("Atualizar do Audition…") { model.updateFromAudition() }.keyboardShortcut("u", modifiers: [.command, .shift])
                Button("Adicionar músicas…") { model.addAudioFiles() }.keyboardShortcut("a", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Salvar") { model.save() }.keyboardShortcut("s")
                Button("Salvar como…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Salvar execução…") { model.saveExecution() }.keyboardShortcut("s", modifiers: [.command, .option])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Desfazer") { model.undoCommand() }.keyboardShortcut("z")
                Button("Refazer") { model.redoCommand() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandMenu("Reprodução") {
                Button("Tocar / pausar (espaço)") { model.togglePlay() }
                Button("Mostrar reprodução") { model.showPlayback() }.keyboardShortcut("l")
                Toggle("Acompanhar a agulha", isOn: $model.follow)
                Divider()
                AmbientMenu(sw: model.ambient)
                Divider()
                Toggle("Roda do controle pelo Bluetooth (apertar e girar)", isOn: Binding(get: { model.controllerBluetooth },
                                                                     set: { v in Task { @MainActor in model.setControllerBluetooth(v) } }))
                Toggle("Inverter o sentido da roda do controle Bluetooth", isOn: $model.controllerInvert)
                    .disabled(!model.controllerBluetooth)
                Divider()
                Button("Ver tudo") { model.timeline?.zoomToFit() }.keyboardShortcut("0")
                Button("Aproximar") { model.timeline?.zoom(by: 1.4) }.keyboardShortcut("=")
                Button("Afastar") { model.timeline?.zoom(by: 0.7) }.keyboardShortcut("-")
                Divider()
                Button("Trilhas mais altas") { model.timeline?.changeTrackHeight(by: 1.2) }.keyboardShortcut("=", modifiers: [.command, .option])
                Button("Trilhas mais baixas") { model.timeline?.changeTrackHeight(by: 1 / 1.2) }.keyboardShortcut("-", modifiers: [.command, .option])
                Button("Ajustar trilhas à janela") { model.timeline?.fitTracks() }
                Divider()
                Toggle("Painel de andamento", isOn: $panelOn).keyboardShortcut("p", modifiers: [.command, .option])
                Menu("Quadros do painel") {
                    Toggle("Música atual", isOn: $showCurrent)
                    Toggle("A seguir", isOn: $showNext)
                    Toggle("Espetáculo", isOn: $showShow)
                    Toggle("Roteiro", isOn: $showNotesCard)
                }
                Divider()
                Button("Agulha B: música anterior (⌥← ou ⌘←)") { model.moveCue(forward: false) }
                Button("Agulha B: próxima música (⌥→ ou ⌘→)") { model.moveCue(forward: true) }
                Button("Limpar agulha B (Esc)") { model.clearCue() }.disabled(model.cue == nil)
                Divider()
                Button("Mover música para cima") { model.moveSelectedSong(by: -1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(model.project.mode != .sequence || model.selectedSongID == nil)
                Button("Mover música para baixo") { model.moveSelectedSong(by: 1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(model.project.mode != .sequence || model.selectedSongID == nil)
                Button("Tocar a seguir (fila)") { model.queueSong() }.keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(model.selectedSongID == nil)
                Button("Tirar da fila") { model.unqueueSong() }
                    .disabled(model.selectedSongID.flatMap { model.project.song($0)?.queuedAt } == nil)
                Button("Voltar à ordem desenhada") { model.restoreDesignedOrder() }
                    .disabled(!model.project.songs.contains { $0.queuedAt != nil })
                Button("Limpar registro da execução") { model.clearExecutionCommand() }
                    .disabled(model.executionCount == 0)
            }
            CommandMenu("Roteiro") {
                Button("Nova anotação na agulha") { model.addNoteAtPlayhead() }.keyboardShortcut("n", modifiers: [.command, .option])
                Button("Apagar anotação") { model.deleteSelectedNote() }.disabled(model.selectedNote == nil)
                Divider()
                Button("Situações…") { model.showNoteTags = true }
                Button("Nova situação…") { _ = model.promptNewNoteTag() }
                Divider()
                Toggle("Mostrar faixa do roteiro", isOn: $model.showNotesLane).keyboardShortcut("r", modifiers: [.command, .option])
                Toggle("Respeitar as paradas (⏸ para a música e espera)", isOn: $model.holdsEnabled)
                Toggle("Quadro Roteiro no painel", isOn: $showNotesCard)
                Divider()
                Button("Colar roteiro (área de transferência)") { model.pasteScript() }
                Button("Importar roteiro de arquivo…") { model.importScriptFile() }
                Divider()
                Button("Copiar roteiro") { model.copyScript() }.disabled(model.project.noteList.isEmpty)
                Button("Exportar roteiro…") { model.exportScriptFile() }.disabled(model.project.noteList.isEmpty)
            }
            CommandGroup(replacing: .help) {
                Button("Atalhos do teclado") { model.showShortcuts = true }.keyboardShortcut("/")
            }
            CommandMenu("Projeto") {
                Toggle("Editar volume na timeline", isOn: $model.volumeMode).keyboardShortcut("e")
                Button("Ponto de volume na agulha") { model.addPointAtPlayhead() }.keyboardShortcut("k")
                Divider()
                Button("Mídias…") { model.showMediaSheet = true }
                Button("Relatório de compatibilidade…") { model.showReport = true }.disabled(model.project.origin == nil)
            }
        }
    }
}

var dragLogPath: String?
func dragLog(_ s: String) {
    guard let p = dragLogPath else { return }
    let line = s + "\n"
    if let h = FileHandle(forWritingAtPath: p) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(toFile: p, atomically: true, encoding: .utf8) }
}
