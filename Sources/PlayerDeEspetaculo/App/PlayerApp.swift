import SwiftUI
import AppKit
import PlayerCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        InputLog.startIfRequested()
        captureIfRequested()
        dragTestIfRequested()
        ambientTestIfRequested()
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
               let v = w.contentView?.superview ?? w.contentView,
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

    /// Diagnóstico: `--teste-ambiente <log>` vira a chave para o ambiente e de volta, sem fonte,
    /// e registra o volume do espetáculo a cada passo.
    private func ambientTestIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--teste-ambiente"), i + 1 < args.count else { return }
        dragLogPath = args[i + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            MainActor.assumeIsolated {
                guard let sw = self.model?.ambient else { exit(1) }
                sw.source = .test
                sw.seconds = 1
                sw.log = { dragLog($0) }
                dragLog("-> ambiente")
                sw.toggle()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    MainActor.assumeIsolated {
                        dragLog("mixer=\(self.model?.engine.engine.mainMixerNode.outputVolume ?? -1) -> espetaculo")
                        sw.toggle()
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
                    MainActor.assumeIsolated { dragLog("mixer=\(self.model?.engine.engine.mainMixerNode.outputVolume ?? -1) fim") }
                    exit(0)
                }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        return MainActor.assumeIsolated { model.confirmDiscard() } ? .terminateNow : .terminateCancel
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
                AmbientMenu(sw: model.ambient, outputs: model.outputs, showOutput: model.outputID)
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
