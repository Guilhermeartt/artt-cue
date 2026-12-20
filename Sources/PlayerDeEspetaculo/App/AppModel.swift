import Foundation
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import PlayerCore

enum TransportStatus: Equatable {
    case empty, preparing, ready, playing, paused, finished
    /// Parou numa parada do roteiro e espera o operador.
    case waiting
    case failed(String)
    case outputLost(String)

    var label: String {
        switch self {
        case .empty: return "Vazio"
        case .preparing: return "Preparando"
        case .ready: return "Pronto"
        case .playing: return "Tocando"
        case .paused: return "Pausado"
        case .finished: return "Fim"
        case .waiting: return "Espera"
        case .failed: return "Falha"
        case .outputLost: return "Saída perdida"
        }
    }
}

/// Valores que mudam a cada quadro, separados para não redesenhar a interface inteira.
final class TransportClock: ObservableObject {
    // Valores de quadro a quadro: sem @Published, chegam às camadas vivas (LiveReadouts) por publishLive().
    var position: Int64 = 0
    var remaining = ""
    var next = ""
    var peakL: Float = 0
    var peakR: Float = 0
    // Mudam raramente: SwiftUI.
    @Published var nowPlaying = "—"
    @Published var clipped = false
    @Published var bufferMemory = 0

    private let observers = NSHashTable<AnyObject>.weakObjects()
    func addObserver(_ o: LiveClockObserver) { observers.add(o) }
    func publishLive() {
        for o in observers.allObjects { (o as? LiveClockObserver)?.clockChanged(self) }
    }
}

func probeMedia(_ url: URL) -> MediaInfo? {
    guard let f = try? AVAudioFile(forReading: url) else { return nil }
    return MediaInfo(sampleRate: f.fileFormat.sampleRate, channels: Int(f.fileFormat.channelCount), frames: f.length)
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var project: Project
    @Published private(set) var fileURL: URL?
    @Published private(set) var dirty = false
    @Published var selectedClips: Set<UUID> = []
    /// Última música arrastada da lista (o macOS 13 não entrega o identificador na área de arraste).
    var draggedSong: UUID?
    /// Música onde a agulha está (tocando ou parada), para o destaque na lista. Nil num intervalo.
    @Published private(set) var playheadSong: UUID?
    @Published var selectedLink: UUID?
    @Published var selectedPoint: UUID?
    /// Anotação do roteiro selecionada (editada no painel da direita).
    @Published var selectedNote: UUID?
    /// Pedido para o editor da anotação pôr o cursor no texto (anotação recém-criada).
    @Published var focusNoteText: UUID?
    /// Projetos abertos ou salvos por último, para Arquivo › Abrir recente (caminhos nas preferências).
    @Published private(set) var recentProjects: [String] = UserDefaults.standard.stringArray(forKey: AppModel.recentKey) ?? []
    static let recentKey = "projetos.recentes"
    /// Respeitar as paradas do roteiro (situações que param a música e esperam o operador).
    @Published var holdsEnabled: Bool = UserDefaults.standard.object(forKey: "roteiro.paradas") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(holdsEnabled, forKey: "roteiro.paradas")
            syncHolds()
            timeline?.notesDidChange()
        }
    }
    /// Anotação em que a reprodução parou e espera o operador.
    @Published var waitingNote: UUID?
    /// Paradas entregues ao motor (tempos), para o "a seguir".
    private(set) var holdTimes: [Int64] = []
    /// Faixa do roteiro embaixo das trilhas (liga e desliga em Roteiro › Mostrar faixa, ⌥⌘R).
    @Published var showNotesLane: Bool = UserDefaults.standard.object(forKey: "timeline.roteiro") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showNotesLane, forKey: "timeline.roteiro")
            timeline?.notesLaneChanged()
        }
    }
    /// Primeira roda do controle MINI_KEYBOARD apertada e girada pelo Bluetooth, lida direto do
    /// aparelho (ControllerHID; precisa da permissão Monitoramento de Entrada). Girar sem apertar
    /// não chega ao Mac pelo Bluetooth. Reprodução › Roda do controle.
    @Published private(set) var controllerBluetooth: Bool = UserDefaults.standard.bool(forKey: "controle.bluetooth")
    /// Inverte o sentido da primeira roda do controle MINI_KEYBOARD pelo Bluetooth
    /// (Reprodução › Inverter o sentido da roda do controle Bluetooth). Pelo cabo não muda nada.
    @Published var controllerInvert: Bool = UserDefaults.standard.bool(forKey: "controle.inverter") {
        didSet { UserDefaults.standard.set(controllerInvert, forKey: "controle.inverter") }
    }
    /// A mesma aceleração que o macOS dá à roda do controle no cabo.
    private var controllerAccel = WheelAcceleration()
    @Published var volumeMode = false
    @Published var follow = true
    @Published private(set) var transport: TransportStatus = .empty
    @Published var message: String?
    @Published private(set) var mediaIssues: [MediaCheck.Issue] = []
    @Published private(set) var outputs: [OutputDevice] = []
    @Published private(set) var outputID: AudioDeviceID?
    @Published var showReport = false
    @Published var showMediaSheet = false
    @Published var showShortcuts = false
    @Published var showNoteTags = false
    @Published var updatePlan: SessionUpdatePlan?
    /// Agulha B (pista B, estilo mesa de DJ): ponto preparado que não mexe no som até "Tocar B".
    /// Estado da sessão de trabalho: não entra no arquivo nem no desfazer.
    @Published private(set) var cue: Int64?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    let clock = TransportClock()
    let engine = PlaybackEngine()
    let waveforms = WaveformStore()
    let devices = AudioDevices()
    /// Chave Espetáculo ⇄ Ambiente (canal secundário).
    let ambient = AmbientSwitch()
    weak var timeline: TimelineNSView?

    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    private var timer: Timer?
    private var keyMonitor: Any?
    private var messageTask: DispatchWorkItem?
    private var lastActive: [UUID] = []
    /// Clipes mudos pela última troca de pista (para o "tocando agora" não citar a música cortada).
    private(set) var silencedNow: Set<UUID> = []
    /// Onde começou o trecho que está tocando (play ou salto): o recuo da chave não passa daqui.
    private var playedFrom: Int64 = 0
    /// Inícios das músicas (ou clipes) em ordem, para "a seguir" no transporte.
    private var upcoming: [(start: Int64, name: String, songID: UUID?)] = []
    /// Extensão de cada música (para saber qual toca e encaixar a fila).
    private(set) var songSpans: [LiveQueue.Span] = []

    // Registro da execução (o que tocou, na ordem, com as horas). Só da sessão; sai em "Salvar execução…".
    var execution: [ExecutionEntry] = []
    @Published var executionCount = 0
    var execOpen = false
    var execSong: UUID?
    var execNext: ExecutionEntry.Entry = .order
    var execBreak = false
    var execQuietUntil = Date.distantPast

    init() {
        project = Project(name: "Sem título", sampleRate: 48_000, mode: .sequence)
        waveforms.updated = { [weak self] in self?.timeline?.needsDisplay = true }
        devices.changed = { [weak self] in
            guard let self else { return }
            self.repinShowOutput()
            self.refreshOutputs()
            self.ambient.devicesChanged()
        }
        engine.configurationChanged = { [weak self] in self?.handleEngineConfigurationChange() }
        refreshOutputs()
        ambient.engine = engine
        ambient.say = { [weak self] t in self?.say(t) }
        ambient.showOutput = { [weak self] in self?.outputID }
        ambient.showIsPlaying = { [weak self] in self?.isPlaying ?? false }
        ambient.pauseShow = { [weak self] in
            guard let self else { return }
            let at = self.engine.position
            self.pause()
            // Recua o trecho que tocou descendo: na volta, ele é ouvido de novo, subindo.
            let t = Crossfade.resumePoint(pausedAt: at, fade: self.project.samples(self.ambient.seconds), floor: self.playedFrom)
            if t < at { self.seek(toSeconds: self.project.seconds(t), silencing: self.silencedNow) }
        }
        ambient.resumeShow = { [weak self] in
            guard let self, !self.project.clips.isEmpty else { return }
            self.play()
            if !self.isPlaying { self.ambient.trace("o play foi recusado: \(self.transport) · \(self.message ?? "")") }
        }
        engine.install(project: project)
        syncHolds()
        startEngine()
        restoreShowOutput()
        ambient.activate()
        ambient.restoreRouting()
        installKeyMonitor()
        setupController()
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Estado

    var isPlaying: Bool { engine.isPlayRequested }

    var selectedClip: Clip? {
        guard selectedClips.count == 1, let id = selectedClips.first else { return nil }
        return project.clip(id)
    }

    var canPlay: Bool { !project.clips.isEmpty && mediaIssues.isEmpty }

    func say(_ text: String, seconds: Double = 5) {
        message = text
        messageTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if self?.message == text { self?.message = nil } }
        }
        messageTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    // MARK: Transporte

    private func startEngine() {
        do {
            try engine.start()
        } catch {
            transport = .outputLost("Não foi possível iniciar a saída de áudio: \(error.localizedDescription)")
        }
    }

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard !project.clips.isEmpty else { say("Adicione músicas ou importe uma sessão."); return }
        guard mediaIssues.isEmpty else {
            say("Há mídias pendentes. Resolva em Projeto › Mídias antes de tocar.")
            showMediaSheet = true
            return
        }
        if transport == .finished {
            say("Fim do espetáculo. Escolha um novo ponto na régua para continuar.")
            return
        }
        if !engine.isRunning {
            startEngine()
            guard engine.isRunning else { return }
        }
        if !isPlaying { playedFrom = clock.position }
        engine.play()
        transport = .playing
        waitingNote = nil
        ambient.showPausedBySwitch = false
        if ambient.ambient && !ambient.fading { say("O espetáculo está andando mudo: a chave está no ambiente.") }
    }

    func pause() {
        engine.pause()
        if transport == .playing { transport = .paused }
    }

    /// Salto deliberado (régua). Preserva o estado tocando/pausado.
    func seek(toSeconds s: Double, silencing clipIDs: Set<UUID> = []) {
        let t = project.samples(max(0, s))
        engine.seek(to: t, silencing: clipIDs)
        silencedNow = clipIDs
        playedFrom = min(t, project.duration)
        noteJump()
        lastActive = []
        clock.position = min(t, project.duration)
        clock.publishLive()
        if transport == .finished || transport == .waiting { transport = .paused }
        waitingNote = nil
        timeline?.updatePlayhead(force: true)
    }

    // MARK: Agulha B

    /// Nome da música (ou clipe) onde a agulha B está.
    var cueName: String {
        guard let c = cue else { return "" }
        return upcoming.last(where: { $0.start <= c + 1 })?.name ?? "início"
    }

    func setCue(seconds s: Double) {
        guard !project.clips.isEmpty else { return }
        cue = min(project.samples(max(0, s)), project.duration)
        if !isPlaying || !follow { timeline?.reveal(seconds: project.seconds(cue!)) }
        timeline?.updatePlayhead(force: true)
    }

    func clearCue() {
        guard cue != nil else { return }
        cue = nil
        timeline?.updatePlayhead(force: true)
    }

    /// ⌥/⌘ ← →: leva a agulha B ao início da música anterior/seguinte.
    /// Sem agulha B, parte da agulha que está tocando (→ prepara a próxima música).
    func moveCue(forward: Bool) {
        guard !project.clips.isEmpty else { NSSound.beep(); return }
        let ref = cue ?? clock.position
        let starts = upcoming.map(\.start)
        let target = forward ? starts.first { $0 > ref } : starts.last { $0 < ref }
        guard let t = target else { NSSound.beep(); return }
        setCue(seconds: project.seconds(t))
    }

    /// Só a música de B soa: clipes de outras músicas que começaram antes de B ficam mudos
    /// (a cauda e o crossfade da anterior não tocam). Sem músicas (sessão importada), nada é silenciado.
    func clipsSilencedByCue(at c: Int64) -> Set<UUID> {
        guard !project.songs.isEmpty else { return [] }
        let spans: [(song: Song, start: Int64, end: Int64)] = project.songs.compactMap { s in
            let cs = s.clipIDs.compactMap { project.clip($0) }
            guard let a = cs.map(\.start).min(), let b = cs.map(\.end).max() else { return nil }
            return (s, a, b)
        }
        let target = spans.filter { $0.start <= c && c < $0.end }.max { $0.start < $1.start }?.song
        let keep = Set(target?.clipIDs ?? [])
        return Set(project.clips.filter { $0.start < c && !keep.contains($0.id) }.map(\.id))
    }

    /// Troca de pista: corta a música atual na hora (rampa técnica de 5 ms) e toca a partir da agulha B.
    func playCue() {
        guard let c = cue else {
            NSSound.beep()
            say("Prepare a agulha B: clique nas faixas ou ⌥→ (próxima música).")
            return
        }
        let name = cueName
        seek(toSeconds: project.seconds(c), silencing: clipsSilencedByCue(at: c))
        cue = nil
        if !isPlaying { play() }
        // "Acompanhar" é global: ligado, a vista segue a agulha como sempre; desligado, a vista fica onde está.
        if follow { timeline?.revealPlayhead(center: false) }
        say("Pista B: tocando \(name) de \(Timecode.format(project.seconds(c), centis: false)).", seconds: 3)
    }

    /// Devolve o foco à timeline (o espaço volta a tocar/pausar depois de editar um campo).
    func focusTimeline() {
        if let t = timeline { t.window?.makeFirstResponder(t) }
    }

    /// Desfazer do menu: num campo de texto desfaz o texto; fora dele, o projeto.
    func undoCommand() {
        if NSApp.keyWindow?.firstResponder is NSText {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        } else if canUndo { undo() } else { NSSound.beep() }
    }

    func redoCommand() {
        if NSApp.keyWindow?.firstResponder is NSText {
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        } else if canRedo { redo() } else { NSSound.beep() }
    }

    func promptRenameSong(_ id: UUID) {
        guard let s = project.song(id) else { return }
        let a = NSAlert()
        a.messageText = "Renomear música"
        let field = NSTextField(string: s.name)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: "Renomear")
        a.addButton(withTitle: "Cancelar")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty && name != s.name { renameSong(id, name) }
    }

    /// Leva a vista até a agulha. Não mexe em "Acompanhar": só o usuário liga e desliga (vale para tudo).
    func showPlayback() {
        timeline?.revealPlayhead(center: true)
    }

    private func tick() {
        let pos = engine.position
        if clock.position != pos { clock.position = pos }
        if engine.shared.finished.load(ordering: .relaxed) && transport == .playing {
            transport = .finished
        } else if transport == .playing && !isPlaying {
            if let h = engine.heldAt {
                // Parada do roteiro: o motor parou sozinho no ponto exato e espera o operador.
                waitingNote = project.timedNotes().first { $0.time == h && project.noteStops($0.note) }?.note.id
                transport = .waiting
            } else {
                transport = .paused
            }
        }
        // Medidor
        let (l, r, c) = engine.takePeaks()
        var nl = max(l, clock.peakL * 0.85), nr = max(r, clock.peakR * 0.85)
        if nl < 0.0005 { nl = 0 }
        if nr < 0.0005 { nr = 0 }
        clock.peakL = nl
        clock.peakR = nr
        if clock.clipped != c { clock.clipped = c }
        updateNowPlaying(pos)
        let here = playingSongID(at: pos)
        if here != playheadSong { playheadSong = here } // só publica quando muda de música
        recordExecution(pos)
        let n = nextText(pos)
        clock.next = n
        clock.publishLive()
        timeline?.updatePlayhead()
        engine.releaseRetired()
    }

    private func updateNowPlaying(_ pos: Int64) {
        guard let plan = engine.currentGraph?.plan else { return }
        let active = plan.active(at: pos).map { plan.entries[$0].clipID }.filter { !silencedNow.contains($0) }
        if active == lastActive, !active.isEmpty || clock.nowPlaying == "—" {
            if let last = active.last {
                clock.remaining = remainingText(clipID: last, pos: pos)
            }
            return
        }
        lastActive = active
        var names: [String] = []
        for id in active {
            let n = project.song(containing: id)?.name ?? project.clip(id)?.name ?? "?"
            if !names.contains(n) { names.append(n) }
        }
        let np = names.isEmpty ? "—" : names.joined(separator: "  →  ")
        if clock.nowPlaying != np { clock.nowPlaying = np }
        clock.remaining = active.last.map { remainingText(clipID: $0, pos: pos) } ?? ""
    }

    private func rebuildUpcoming() {
        songSpans = LiveQueue.spans(project)
        if !project.songs.isEmpty {
            upcoming = project.songs.compactMap { s in
                s.clipIDs.compactMap { project.clip($0)?.start }.min().map {
                    (start: $0, name: s.queuedAt != nil ? "↻ \(s.name)" : s.name, songID: Optional(s.id))
                }
            }.sorted { $0.start < $1.start }
        } else {
            var seen = Set<Int64>()
            upcoming = project.clips.sorted { $0.start < $1.start }
                .filter { seen.insert($0.start).inserted }
                .map { (start: $0.start, name: $0.name, songID: nil) }
        }
    }

    /// "a seguir: Nome · em 00:12 · crossfade 3,0 s"
    private func nextText(_ pos: Int64) -> String {
        guard let i = upcoming.firstIndex(where: { $0.start > pos }) else {
            return project.clips.isEmpty ? "" : "a seguir: fim em \(Timecode.format(project.seconds(max(0, project.duration - pos)), centis: false))"
        }
        let n = upcoming[i]
        var s = "a seguir: \(n.name) · em \(Timecode.format(project.seconds(n.start - pos), centis: false))"
        if holdTimes.contains(where: { $0 > pos && $0 <= n.start }) { s += " · ⏸ espera o operador" }
        if project.mode == .sequence, i > 0, let prev = upcoming[i - 1].songID {
            let l = project.link(from: prev) ?? Link(fromSongID: prev)
            switch l.kind {
            case .cut: s += " · corte"
            case .crossfade: s += String(format: " · crossfade %.1f s", l.duration)
            case .pause: s += String(format: " · após pausa %.1f s", l.duration)
            }
        }
        return s
    }

    private func remainingText(clipID: UUID, pos: Int64) -> String {
        let ids = project.song(containing: clipID)?.clipIDs ?? [clipID]
        let end = ids.compactMap { project.clip($0)?.end }.max() ?? pos
        return Timecode.format(project.seconds(max(0, end - pos)))
    }

    // MARK: Saída de áudio

    func refreshOutputs() {
        outputs = AudioDevices.outputs()
        outputID = engine.currentOutputDevice()
        if let id = outputID, !outputs.contains(where: { $0.id == id }) {
            outputLost("A saída selecionada foi desconectada.")
        }
    }

    /// Fixa a saída do espetáculo: a última escolhida; sem escolha, a saída do Mac, desde que não
    /// seja um aparelho virtual. Fixada, ela não muda quando a saída de som do Mac muda.
    private func restoreShowOutput() {
        let saved = UserDefaults.standard.string(forKey: "saida.espetaculo")
        let current = outputID
        var pick = outputs.first { $0.uid == saved }
        if pick == nil, let c = current, AudioDevices.isVirtual(c) {
            pick = outputs.first { !AudioDevices.isVirtual($0.id) }
        }
        if pick == nil { pick = outputs.first { $0.id == current } }
        guard let p = pick, engine.setOutputDevice(p.id) else { return }
        pinnedOutputUID = p.uid
        outputID = p.id
        startEngine()
    }

    /// Saída em que o espetáculo fica preso (UID do aparelho).
    private var pinnedOutputUID: String?

    /// O motor de áudio segue a saída de som do Mac quando ela muda. Se a saída do espetáculo
    /// continua conectada, volta para ela na hora, sem pausar. Devolve true se ficou tudo certo.
    @discardableResult
    private func repinShowOutput() -> Bool {
        guard let uid = pinnedOutputUID, let dev = AudioDevices.outputs().first(where: { $0.uid == uid }) else { return false }
        if engine.currentOutputDevice() == dev.id && engine.isRunning { return true }
        guard engine.setOutputDevice(dev.id) else { return false }
        outputID = dev.id
        startEngine()
        return engine.isRunning
    }

    func selectOutput(_ id: AudioDeviceID) {
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        if engine.setOutputDevice(id) {
            outputID = id
            pinnedOutputUID = outputs.first { $0.id == id }?.uid
            UserDefaults.standard.set(pinnedOutputUID, forKey: "saida.espetaculo")
            startEngine()
            ambient.devicesChanged()
            if case .outputLost = transport { transport = project.clips.isEmpty ? .empty : .paused }
            say("Saída: \(outputs.first { $0.id == id }?.name ?? "?"). Tocar retoma em \(Timecode.format(project.seconds(engine.position))).")
        } else {
            say("Não foi possível usar essa saída.")
        }
    }

    private func outputLost(_ why: String) {
        let wasPlaying = isPlaying
        engine.pause()
        transport = .outputLost(why)
        if wasPlaying {
            say("\(why) Reprodução interrompida em \(Timecode.format(project.seconds(engine.position))). Escolha uma saída e toque para retomar.", seconds: 30)
        }
    }

    private func handleEngineConfigurationChange() {
        // O sistema para o motor quando a saída muda ou some.
        if repinShowOutput() {
            refreshOutputs()
            ambient.devicesChanged()
            return
        }
        if !engine.isRunning {
            outputLost("A saída de áudio mudou ou foi desconectada.")
            refreshOutputs()
        }
    }

    // MARK: Teclado

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            // O monitor local roda na thread principal; a caixa só atravessa o isolamento.
            let box = EventBox(event: event)
            return MainActor.assumeIsolated {
                let e = box.event!
                switch e.type {
                case .keyDown:
                    self.lastCommandDown = -1 // ⌘ seguido de tecla é atalho, não o aperto do botão
                    return EventBox(event: self.handleKey(e))
                case .keyUp: return EventBox(event: self.handleControlArrowUp(e))
                default:
                    if e.keyCode == 59 || e.keyCode == 62, e.modifierFlags.contains(.control) { self.lastControlDown = e.timestamp }
                    self.noteChord(e)
                    self.handleLoneCommand(e)
                    return EventBox(event: e)
                }
            }.event
        }
    }

    /// Controle Bluetooth de navegação (MINI_KEYBOARD): manda ⌃← / ⌃→ para "trocar de área de
    /// trabalho". Mesmo com o atalho do macOS desligado, o sistema retém o aperto da seta e o app
    /// só recebe "⌃ aperta, ⌃ solta, seta solta" em poucos milissegundos. Esse padrão vira zoom.
    /// Se o aperto chegar (⌃← / ⌃→ de verdade), o zoom já foi feito em handleKey e o soltar é ignorado.
    private var lastControlDown: TimeInterval = -1
    private var arrowDownSeen: Set<UInt16> = []
    /// Modificadores apertados juntos no último instante (o controle aperta ⌃⌥⌘ de uma vez).
    /// Com ⌥⌘ junto do ⌃, a seta solta sem aperto é o giro da roda de cima, não o zoom.
    private var chordMods: NSEvent.ModifierFlags = []
    private var chordTime: TimeInterval = -1
    private var chordOpen = false

    private func noteChord(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Todos soltos: o acorde fecha, mas fica lembrado para a seta que solta logo depois.
        guard !mods.isEmpty else { chordOpen = false; return }
        if !chordOpen || event.timestamp - chordTime > 0.25 { chordMods = [] } // novo acorde
        chordOpen = true
        chordMods.formUnion(mods)
        chordTime = event.timestamp
    }

    /// Aperto do botão giratório do mesmo controle: manda só ⌘, apertado e solto em poucos
    /// milissegundos, sem outra tecla no meio. Vira "Ver tudo" (a timeline inteira na tela).
    /// Um ⌘ sozinho no teclado comum, solto em menos de 0,15 s, faz o mesmo (só muda a vista).
    private var lastCommandDown: TimeInterval = -1

    private func handleLoneCommand(_ event: NSEvent) {
        guard event.keyCode == 55 || event.keyCode == 54 else { lastCommandDown = -1; return }
        let others: NSEvent.ModifierFlags = [.option, .control, .shift]
        if event.modifierFlags.contains(.command) {
            lastCommandDown = event.modifierFlags.intersection(others).isEmpty ? event.timestamp : -1
            return
        }
        defer { lastCommandDown = -1 }
        guard lastCommandDown >= 0, event.timestamp - lastCommandDown < 0.15 else { return }
        guard NSApp.modalWindow == nil, let w = event.window ?? NSApp.keyWindow, w === timeline?.window,
              w.attachedSheet == nil, !(w.firstResponder is NSText) else {
            InputLog.note("controle: aperto ignorado (diálogo, folha ou campo de texto com foco)")
            return
        }
        InputLog.note("controle: aperto → Ver tudo")
        timeline?.zoomToFit()
    }

    private func handleControlArrowUp(_ event: NSEvent) -> NSEvent? {
        let key = event.keyCode
        guard key == 123 || key == 124 else { return event }
        if arrowDownSeen.remove(key) != nil { return event }
        guard event.timestamp - lastControlDown < 0.25 else { return event }
        guard NSApp.modalWindow == nil, let w = event.window ?? NSApp.keyWindow, w === timeline?.window,
              w.attachedSheet == nil, !(w.firstResponder is NSText) else { return event }
        lastControlDown = -1
        if chordMods.isSuperset(of: [.option, .command]), event.timestamp - chordTime < 0.25 {
            // ⌃⌥⌘ + seta com o aperto retido pelo sistema: giro da roda de cima → anda a vista.
            chordMods = []
            InputLog.note("controle: ⌃⌥⌘\(key == 124 ? "→" : "←") (só o soltar) → anda a vista")
            controllerClick(right: key == 124)
            return nil
        }
        InputLog.note("controle: ⌃\(key == 124 ? "→" : "←") → zoom")
        timeline?.zoom(by: key == 124 ? 1.25 : 0.8)
        return nil
    }

    private struct EventBox: @unchecked Sendable { let event: NSEvent? }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.keyCode
        if (key == ControllerRemap.rightKey || key == ControllerRemap.leftKey) && mods.isEmpty {
            // Só aparecem se o remapeamento um dia entregar F18/F17; a leitura direta já anda a vista.
            if !ControllerHID.shared.isRunning, !event.isARepeat { controllerClick(right: key == ControllerRemap.rightKey) }
            return nil
        }
        if (key == 123 || key == 124) && mods == [.control, .option, .command] {
            // ⌃⌥⌘← / ⌃⌥⌘→: o giro da roda de cima do controle, reprogramado para teclas (o giro de
            // fábrica é roda de mouse, que o Bluetooth não leva). Anda a vista como a roda no cabo.
            arrowDownSeen.insert(key) // o soltar desta seta não é o "⌃ + seta" do zoom
            controllerClick(right: key == 124)
            return nil
        }
        // Teclas do transporte: espaço, ⌥/⌘ ← → (agulha B), Esc (limpar B).
        // "Tocar B" não tem tecla, a pedido do usuário: só o botão da tela.
        let handled: Bool
        switch key {
        case 49: handled = mods.isEmpty || mods == .shift || mods == .command
        case 123, 124: handled = mods == .option || mods == .command || mods == .control
        case 53: handled = mods.isEmpty && cue != nil
        default: handled = false
        }
        // + e − sozinhos: zoom, como no Audition. Segurar a tecla repete.
        let zoom = mods.isEmpty || mods == .shift ? ZoomKeys.factor(for: event.charactersIgnoringModifiers) : nil
        guard handled || zoom != nil else { return event }
        // Diálogo modal, folha ou campo de texto com foco: as teclas são deles.
        if NSApp.modalWindow != nil { return event }
        guard let w = event.window ?? NSApp.keyWindow, w === timeline?.window, w.attachedSheet == nil else { return event }
        if w.firstResponder is NSText { return event }
        if let zoom { timeline?.zoom(by: zoom); return nil }
        switch key {
        case 49 where mods == .command:
            // ⌘Espaço: aperto do botão giratório do controle de navegação → Ver tudo.
            // O Spotlight fica desligado enquanto o app está na frente (HotkeyGuard).
            if !event.isARepeat { InputLog.note("controle: ⌘Espaço → Ver tudo"); timeline?.zoomToFit() }
        case 49:
            if event.isARepeat { return nil } // segurar o espaço não repete a alternância
            togglePlay()
        case 123, 124:
            arrowDownSeen.insert(key)
            if mods == .control {
                // ⌃← / ⌃→: zoom (é o que o controle Bluetooth de navegação manda; só chega
                // ao app com o atalho "Mover um espaço" do macOS desligado). Nunca mexe no som.
                timeline?.zoom(by: key == 124 ? 1.25 : 0.8)
            } else {
                moveCue(forward: key == 124)
            }
        case 53:
            // Esc: primeiro cancela gesto ou seleção (timeline); sem eles, limpa a agulha B.
            if timeline?.isRulerDragging == true || !selectedClips.isEmpty || selectedLink != nil || selectedNote != nil { return event }
            clearCue()
        default:
            return event
        }
        return nil
    }

    // MARK: Roda do controle pelo Bluetooth

    private func setupController() {
        ControllerHID.shared.onClick = { [weak self] right in self?.controllerClick(right: right) }
        if controllerBluetooth, ControllerHID.granted { startController() }
        // Permissão dada nos Ajustes com o app aberto: tenta de novo ao voltar para o app.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.controllerBluetooth, !ControllerHID.shared.isRunning, ControllerHID.granted else { return }
                if self.startController() { self.say("Roda do controle pelo Bluetooth ligada.") }
            }
        }
    }

    @discardableResult
    private func startController() -> Bool {
        let ok = ControllerHID.shared.start()
        ControllerRemap.enabled = ok
        return ok
    }

    /// Reprodução › Roda do controle pelo Bluetooth.
    func setControllerBluetooth(_ on: Bool) {
        func store(_ v: Bool) {
            controllerBluetooth = v
            UserDefaults.standard.set(v, forKey: "controle.bluetooth")
        }
        guard on else {
            ControllerHID.shared.stop()
            ControllerRemap.enabled = false
            store(false)
            return
        }
        if ControllerHID.granted {
            store(true)
            if startController() { say("Roda do controle pelo Bluetooth ligada.") }
            else { say("Não foi possível ler o controle. Confira se ele está ligado e no Bluetooth.") }
            return
        }
        let a = NSAlert()
        a.messageText = "Andar a timeline apertando e girando a primeira roda pelo Bluetooth"
        a.informativeText = """
        Pelo Bluetooth, girar a primeira roda do MINI_KEYBOARD sem apertar não chega ao Mac: no cabo \
        ela é uma roda de mouse, e pelo Bluetooth o controle não tem mouse. Apertando e girando, ela \
        manda as teclas de volume do Mac. Com esta opção, o ARTT Cue lê esses cliques direto do \
        controle, anda a timeline como a roda no cabo e, enquanto está na frente, impede que eles \
        mudem o volume do Mac.

        O macOS só permite ler o controle com a permissão Monitoramento de Entrada, porque ele também \
        é um teclado. Na prática, essa permissão deixaria o app receber o que é digitado em qualquer \
        aplicativo; o ARTT Cue lê só as teclas de volume desse controle. Dá para desligar quando quiser.

        Na próxima tela, ative o ARTT Cue em Ajustes do Sistema › Privacidade e Segurança › \
        Monitoramento de Entrada. Depois de cada atualização do app pode ser preciso tirar o ARTT Cue \
        da lista (botão −) e ligar esta opção de novo.
        """
        a.addButton(withTitle: "Continuar")
        a.addButton(withTitle: "Cancelar")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        store(true)
        if ControllerHID.requestAccess(), startController() {
            say("Roda do controle pelo Bluetooth ligada.")
            return
        }
        if ControllerHID.denied,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
        say("Ative o ARTT Cue em Monitoramento de Entrada e volte para o app. Se ele já aparece ligado, "
            + "tire-o da lista com − e ligue esta opção de novo.", seconds: 20)
    }

    /// Um clique da primeira roda do controle, apertada e girada, pelo Bluetooth. Faz o mesmo que
    /// essa roda girada sem apertar faz no cabo: anda a vista na horizontal, com a aceleração do
    /// macOS, e nunca mexe na reprodução.
    /// Girar para a direita equivale ao deltaY positivo da roda no cabo (a vista volta no tempo).
    private func controllerClick(right: Bool) {
        guard NSApp.isActive, NSApp.modalWindow == nil, let tl = timeline, let w = tl.window,
              w.isKeyWindow || w.isMainWindow, w.attachedSheet == nil else {
            InputLog.note("controle: roda ignorada (app sem foco, diálogo ou folha aberta)")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let lines = controllerAccel.step(at: now, sign: right ? 1 : -1) * (controllerInvert ? -1 : 1)
        // Como TimelineView.scrollWheel com roda sem precisão: 10 pontos por linha, deltaY > 0 volta.
        tl.nudge(points: CGFloat(-lines * 10))
        InputLog.note(String(format: "controle: roda %@ → %.2f linhas (vista %@)", right ? "→" : "←", lines, lines > 0 ? "volta" : "avança"))
    }

    // MARK: Edição com desfazer

    /// Aplica uma alteração. Alterações estruturais e de volume exigem a reprodução pausada.
    func edit(requiresPause: Bool = true, _ body: (inout Project) -> Void) {
        if requiresPause && isPlaying {
            say("Pause a reprodução para alterar a sequência, as transições ou o volume.")
            NSSound.beep()
            return
        }
        pushUndo()
        var p = project
        body(&p)
        if p.mode == .sequence { p.applySequenceLayout() }
        p.reanchorNotes(previous: project)
        commit(p)
    }

    /// Início de um gesto contínuo (arrastar ponto): um único passo de desfazer.
    func beginGesture() -> Bool {
        if isPlaying {
            say("Pause a reprodução para editar o volume.")
            NSSound.beep()
            return false
        }
        pushUndo()
        return true
    }

    func editLive(_ body: (inout Project) -> Void) {
        var p = project
        body(&p)
        commit(p)
    }

    private func pushUndo() {
        undoStack.append(project)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        canUndo = true
        canRedo = false
    }

    private func commit(_ p: Project) {
        project = p
        dirty = true
        projectChanged()
    }

    /// Tocando, só se desfaz o que não mexe no que já tocou (fila, ordem das próximas músicas).
    private func liveSafe(_ target: Project) -> Bool {
        !isPlaying || LiveQueue.unchangedBefore(project, target, at: engine.position)
    }

    func undo() {
        guard let prev = undoStack.last else { return }
        guard liveSafe(prev) else { NSSound.beep(); say("Pause para desfazer: isso mexe na música que está tocando ou no que já tocou."); return }
        undoStack.removeLast()
        redoStack.append(project)
        keepingPlayhead { commit(prev) }
        canUndo = !undoStack.isEmpty
        canRedo = true
        if isPlaying { say("Desfeito.") }
    }

    func redo() {
        guard let next = redoStack.last else { return }
        guard liveSafe(next) else { NSSound.beep(); say("Pause para refazer: isso mexe na música que está tocando ou no que já tocou."); return }
        redoStack.removeLast()
        undoStack.append(project)
        keepingPlayhead { commit(next) }
        canUndo = true
        canRedo = !redoStack.isEmpty
    }

    private func projectChanged() {
        // O silêncio do Tocar B segue valendo no plano novo (fila ao vivo com a música tocando).
        silencedNow = silencedNow.filter { project.clip($0) != nil }
        engine.install(project: project, silencing: silencedNow)
        syncHolds()
        for m in project.media where m.frames > 0 { waveforms.request(path: m.path) }
        selectedClips = selectedClips.filter { project.clip($0) != nil }
        if let l = selectedLink, project.song(l) == nil { selectedLink = nil }
        if let n = selectedNote, !project.noteList.contains(where: { $0.id == n }) { selectedNote = nil }
        lastActive = []
        rebuildUpcoming()
        if let c = cue, c > project.duration { cue = nil }
        timeline?.projectDidChange()
    }

    private func setProject(_ p: Project, url: URL?) {
        pause()
        waitingNote = nil
        project = p
        fileURL = url
        if let url { noteRecent(url) }
        dirty = url == nil && !p.clips.isEmpty
        undoStack.removeAll()
        redoStack.removeAll()
        canUndo = false
        canRedo = false
        selectedClips = []
        selectedLink = nil
        selectedPoint = nil
        selectedNote = nil
        engine.seek(to: 0)
        clock.position = 0
        clock.publishLive()
        cue = nil
        clearExecution()
        ambient.showPausedBySwitch = false
        projectChanged()
        verifyMedia()
        timeline?.zoomToFit()
    }

    func verifyMedia() {
        let p = project
        transport = p.clips.isEmpty ? .empty : .preparing
        DispatchQueue.global(qos: .userInitiated).async {
            let issues = MediaCheck.verify(p, probe: probeMedia)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.mediaIssues = issues
                    if case .outputLost = self.transport { return }
                    self.transport = p.clips.isEmpty ? .empty : (issues.isEmpty ? .ready : .failed("\(issues.count) mídia(s) pendente(s)"))
                    if !issues.isEmpty { self.showMediaSheet = true }
                }
            }
        }
    }

    // MARK: Arquivo

    func newProject() {
        guard confirmDiscard() else { return }
        setProject(Project(name: "Sem título", sampleRate: 48_000, mode: .sequence), url: nil)
    }

    func confirmDiscard() -> Bool {
        guard dirty else { return true }
        let a = NSAlert()
        a.messageText = "Há alterações não salvas em “\(project.name)”."
        a.informativeText = "Deseja salvar antes de continuar?"
        a.addButton(withTitle: "Salvar")
        a.addButton(withTitle: "Cancelar")
        a.addButton(withTitle: "Descartar")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func openProject() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ProjectStore.fileExtension) ?? .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            setProject(try loadProject(url), url: url)
            dirty = false
        } catch {
            presentError("Não foi possível abrir o projeto.", error)
        }
    }

    /// Lê o projeto e, se ele veio de outro computador, acha as músicas que estão ao lado dele
    /// (na pasta do projeto ou numa subpasta, como "Músicas"). Os caminhos novos ficam
    /// gravados na próxima vez que o projeto for salvo.
    private func loadProject(_ url: URL) throws -> Project {
        let (p, found) = MediaRelocator.relocateMissing(try ProjectStore.load(url), near: url)
        if found > 0 {
            let n = found == 1 ? "1 música encontrada" : "\(found) músicas encontradas"
            DispatchQueue.main.async { MainActor.assumeIsolated { self.say("\(n) ao lado do projeto.") } }
        }
        return p
    }

    /// Abre um projeto (.espetaculo) ou importa uma sessão (.sesx) por caminho
    /// (linha de comando, duplo clique no Finder).
    func open(url: URL) {
        switch url.pathExtension.lowercased() {
        case "sesx":
            transport = .preparing
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try SESXImporter.importSession(url: url, probe: probeMedia) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch result {
                        case .success(let p): self.setProject(p, url: nil); self.showReport = true
                        case .failure(let e): self.presentError("Não foi possível importar a sessão.", e)
                        }
                    }
                }
            }
        default:
            do {
                setProject(try loadProject(url), url: url)
                dirty = false
            } catch {
                presentError("Não foi possível abrir o projeto.", error)
            }
        }
    }

    @discardableResult
    func save() -> Bool {
        guard let url = fileURL else { return saveAs() }
        var toSave = project
        var keepOnScreen = false
        let queued = LiveQueue.queued(project)
        if !queued.isEmpty {
            switch askSaveWithQueue(count: queued.count) {
            case .designed: toSave = LiveQueue.designed(project); keepOnScreen = true
            case .withQueue: toSave = LiveQueue.adoptingQueue(project)
            case .cancel: return false
            }
        }
        do {
            let saved = try ProjectStore.save(toSave, to: url)
            if keepOnScreen {
                // A fila continua na tela (a execução segue); o arquivo guarda a ordem desenhada.
                project.revision = saved.revision
                say("Ordem desenhada salva (revisão \(saved.revision)). A fila continua na tela; para guardar como tocou, use Arquivo › Salvar execução…", seconds: 8)
            } else {
                let hadQueue = !queued.isEmpty
                project = saved
                if hadQueue { rebuildUpcoming(); timeline?.needsDisplay = true } // as marcas ↻ saem da tela
                say(hadQueue ? "Projeto salvo com a ordem que tocou (revisão \(saved.revision))." : "Projeto salvo (revisão \(saved.revision)).")
            }
            dirty = false
            noteRecent(url)
            return true
        } catch {
            presentError("Não foi possível salvar.", error)
            return false
        }
    }

    // MARK: Abrir recente

    private func noteRecent(_ url: URL) {
        setRecent(RecentProjects.adding(url.path, to: recentProjects))
    }

    private func setRecent(_ list: [String]) {
        guard list != recentProjects else { return }
        recentProjects = list
        UserDefaults.standard.set(list, forKey: Self.recentKey)
    }

    func clearRecentProjects() { setRecent([]) }

    /// Arquivo › Abrir recente. Se o arquivo sumiu (movido, renomeado ou disco desconectado),
    /// avisa e deixa escolher entre tirar da lista ou manter.
    func openRecent(_ path: String) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            let a = NSAlert()
            a.messageText = "“\(url.deletingPathExtension().lastPathComponent)” não foi encontrado."
            a.informativeText = "O projeto não está mais em \(url.deletingLastPathComponent().path). Ele pode ter sido movido, renomeado ou apagado, ou o disco pode estar desconectado."
            a.addButton(withTitle: "Tirar da lista")
            a.addButton(withTitle: "Manter na lista")
            if a.runModal() == .alertFirstButtonReturn { setRecent(RecentProjects.removing(path, from: recentProjects)) }
            return
        }
        // O projeto que já está aberto e salvo: nada a fazer (não volta a agulha ao início).
        if !dirty, let f = fileURL, f.standardizedFileURL == url.standardizedFileURL { return }
        guard confirmDiscard() else { return }
        open(url: url)
    }

    @discardableResult
    func saveAs() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ProjectStore.fileExtension) ?? .json]
        panel.nameFieldStringValue = "\(project.name).\(ProjectStore.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let (oldURL, oldName) = (fileURL, project.name)
        fileURL = url
        project.name = url.deletingPathExtension().lastPathComponent
        if save() { return true }
        fileURL = oldURL // cancelado ou falhou: o projeto continua sendo o de antes
        project.name = oldName
        return false
    }

    func presentError(_ title: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.runModal()
    }

    // MARK: Importação e atualização do Audition

    func importSession() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sesx") ?? .xml]
        panel.message = "Escolha a sessão multitrack do Audition (.sesx)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transport = .preparing
        say("Lendo a sessão e conferindo as mídias…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try SESXImporter.importSession(url: url, probe: probeMedia) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let p):
                        self.setProject(p, url: nil)
                        self.showReport = true
                    case .failure(let e):
                        self.transport = self.project.clips.isEmpty ? .empty : .paused
                        self.presentError("Não foi possível importar a sessão.", e)
                    }
                }
            }
        }
    }

    func updateFromAudition() {
        guard let origin = project.origin else {
            say("Este projeto não veio de uma sessão do Audition.")
            return
        }
        guard !isPlaying else {
            say("Pause a reprodução para atualizar do Audition.")
            return
        }
        let url = URL(fileURLWithPath: origin.path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            say("Sessão não encontrada em \(origin.path).")
            return
        }
        say("Lendo a sessão salva no Audition…")
        let current = project
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> SessionUpdatePlan in
                let imported = try SESXImporter.importSession(url: url, probe: probeMedia)
                return SessionUpdater.prepare(current: current, imported: imported)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let plan): self.updatePlan = plan
                    case .failure(let e): self.presentError("Não foi possível ler a sessão.", e)
                    }
                }
            }
        }
    }

    func applyUpdate(_ plan: SessionUpdatePlan) {
        guard !isPlaying else { say("Pause a reprodução para aplicar a atualização."); return }
        let pos = engine.position
        pushUndo()
        commit(plan.newProject)
        engine.seek(to: min(pos, project.duration))
        updatePlan = nil
        verifyMedia()
        if fileURL != nil {
            save()
        } else {
            say("Atualização aplicada. Salve o projeto para guardar a nova revisão.")
        }
    }

    // MARK: Sequência simples

    func addAudioFiles() {
        guard project.mode == .sequence else {
            say("Em sessões importadas, acrescente músicas no Audition e use “Atualizar do Audition”.")
            return
        }
        guard !isPlaying else { say("Pause para acrescentar músicas."); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        DispatchQueue.global(qos: .userInitiated).async {
            let infos = urls.map { ($0, probeMedia($0)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.addProbed(infos) }
            }
        }
    }

    private func addProbed(_ infos: [(URL, MediaInfo?)]) {
        var bad: [String] = []
        var added: [String] = []
        let after = songIDForSelection.flatMap { project.songIndex($0) }
        var insertAt = after.map { $0 + 1 } ?? project.songs.count
        let whereText = after.map { "depois de \(project.songs[$0].name)" } ?? "no fim da sequência"
        edit { p in
            while p.tracks.count < 2 { p.tracks.append(Track(name: p.tracks.isEmpty ? "A" : "B")) }
            for (url, info) in infos {
                guard let info, info.frames > 0 else { bad.append(url.lastPathComponent); continue }
                let attrs = MediaLocator.fileAttributes(url)
                let m = Media(path: url.path, sampleRate: info.sampleRate, channels: info.channels, frames: info.frames,
                              fileSize: attrs.size, modified: attrs.modified)
                p.media.append(m)
                let length = Int64((Double(info.frames) * p.sampleRate / info.sampleRate).rounded(.down))
                let color = ClipColor.cycling(p.songs.count)
                let name = url.deletingPathExtension().lastPathComponent
                let c = Clip(name: name, trackID: p.tracks[0].id, mediaID: m.id, start: 0, length: length, sourceIn: 0, color: color)
                p.clips.append(c)
                // Entra depois da música selecionada (na ordem escolhida); sem seleção, no fim.
                p.songs.insert(Song(name: name, color: color, clipIDs: [c.id]), at: insertAt)
                insertAt += 1
                added.append(name)
            }
        }
        if !added.isEmpty {
            say(added.count == 1 ? "\(added[0]) entrou " + whereText + "." : "\(added.count) músicas entraram " + whereText + ".", seconds: 5)
        }
        if !bad.isEmpty { say("Não foi possível ler: \(bad.joined(separator: ", ")).") }
        verifyMedia()
    }

    /// Muda a ordem (arraste na lista Sequência). Tocando, só o que ainda não tocou.
    func moveSongs(from: IndexSet, to: Int) {
        var order = project.songs
        order.move(fromOffsets: from, toOffset: to)
        guard order.map(\.id) != project.songs.map(\.id) else { return } // soltou no mesmo lugar
        let ok = editOrder("Tocando, só dá para mudar a ordem das músicas que ainda não começaram. Pause para mexer nas outras.") {
            $0.songs.move(fromOffsets: from, toOffset: to)
        }
        if ok, let i = from.first, project.songs.indices.contains(to > i ? to - 1 : to) {
            let moved = to > i ? project.songs[to - 1] : project.songs[to]
            say("\(moved.name) agora é a \(project.songIndex(moved.id).map { $0 + 1 } ?? 0)ª. ⌘Z desfaz.")
        }
    }

    /// Menu Mover para cima/baixo/início/fim: `index` é a posição final.
    func moveSong(_ id: UUID, to index: Int) {
        guard let i = project.songIndex(id), index >= 0, index < project.songs.count, index != i else { return }
        moveSongs(from: [i], to: index > i ? index + 1 : index)
        selectSong(id)
    }

    /// Move a música selecionada uma posição (⌥⌘↑ / ⌥⌘↓).
    func moveSelectedSong(by delta: Int) {
        guard project.mode == .sequence, let id = songIDForSelection, let i = project.songIndex(id) else { NSSound.beep(); return }
        moveSong(id, to: i + delta)
    }

    var songIDForSelection: UUID? {
        guard let c = selectedClips.first else { return nil }
        return project.song(containing: c)?.id
    }

    func removeSong(_ id: UUID) {
        edit { p in
            guard let s = p.song(id) else { return }
            if p.mode == .sequence {
                p.clips.removeAll { s.clipIDs.contains($0.id) }
                let used = Set(p.clips.map(\.mediaID))
                p.media.removeAll { !used.contains($0.id) }
            }
            p.songs.removeAll { $0.id == id }
            p.links.removeAll { $0.fromSongID == id }
        }
    }

    func applyLink(_ link: Link) {
        let errors: [Int: String] = {
            var copy = project
            if let i = copy.links.firstIndex(where: { $0.fromSongID == link.fromSongID }) { copy.links[i] = link } else { copy.links.append(link) }
            return copy.computeSequenceLayout().errors
        }()
        if let idx = project.songIndex(link.fromSongID), let err = errors[idx] {
            say(err)
            NSSound.beep()
            return
        }
        edit { p in
            if let i = p.links.firstIndex(where: { $0.fromSongID == link.fromSongID }) { p.links[i] = link } else { p.links.append(link) }
        }
    }

    // MARK: Músicas em sessão importada (associação explícita)

    func createSongFromSelection() {
        let ids = project.clips.filter { selectedClips.contains($0.id) }.sorted { $0.start < $1.start }.map(\.id)
        guard let first = ids.first.flatMap({ project.clip($0) }) else { say("Selecione um ou mais clipes na timeline."); return }
        if let taken = ids.first(where: { project.song(containing: $0) != nil }) {
            say("O clipe \(project.clip(taken)?.name ?? "") já pertence a uma música.")
            return
        }
        edit(requiresPause: false) { p in
            p.songs.append(Song(name: first.name, color: first.color, clipIDs: ids))
            AppModel.sortSongsByStart(&p)
        }
    }

    private static func sortSongsByStart(_ p: inout Project) {
        let snapshot = p
        func first(_ s: Song) -> Int64 { s.clipIDs.compactMap { snapshot.clip($0)?.start }.min() ?? 0 }
        p.songs.sort { first($0) < first($1) }
    }

    func createSongPerClip() {
        edit(requiresPause: false) { p in
            for c in p.clips.sorted(by: { $0.start < $1.start }) where p.song(containing: c.id) == nil {
                p.songs.append(Song(name: c.name, color: c.color, clipIDs: [c.id]))
            }
            AppModel.sortSongsByStart(&p)
        }
    }

    func renameSong(_ id: UUID, _ name: String) {
        edit(requiresPause: false) { p in
            if let i = p.songIndex(id) { p.songs[i].name = name }
        }
    }

    func setSongColor(_ id: UUID, _ color: ClipColor) {
        edit(requiresPause: false) { p in
            guard let i = p.songIndex(id) else { return }
            p.songs[i].color = color
            for cid in p.songs[i].clipIDs {
                if let ci = p.clipIndex(cid) { p.clips[ci].color = color; p.clips[ci].overrides.insert("color") }
            }
        }
    }

    // MARK: Clipe: cor, nome, ganho, envelope

    func setClipColor(_ ids: Set<UUID>, _ color: ClipColor) {
        edit(requiresPause: false) { p in
            for id in ids { if let i = p.clipIndex(id) { p.clips[i].color = color; p.clips[i].overrides.insert("color") } }
        }
    }

    func renameClip(_ id: UUID, _ name: String) {
        edit(requiresPause: false) { p in
            guard let i = p.clipIndex(id) else { return }
            let old = p.clips[i].name
            p.clips[i].name = name
            p.clips[i].overrides.insert("name")
            // Música de um clipe só, com o mesmo nome: acompanha a troca.
            if let s = p.song(containing: id), s.clipIDs.count == 1, s.name == old, let k = p.songIndex(s.id) {
                p.songs[k].name = name
            }
        }
    }

    func setGain(_ id: UUID, _ db: Double) {
        edit { p in
            if let i = p.clipIndex(id) { p.clips[i].gainDB = min(24, max(Gain.silenceDB, db)); p.clips[i].overrides.insert("gain") }
        }
    }

    func setFade(_ id: UUID, isIn: Bool, _ fade: Fade) {
        edit { p in
            guard let i = p.clipIndex(id) else { return }
            var f = fade
            f.length = max(0, min(f.length, p.clips[i].length))
            if isIn { p.clips[i].fadeIn = f; p.clips[i].overrides.insert("fadeIn") } else { p.clips[i].fadeOut = f; p.clips[i].overrides.insert("fadeOut") }
        }
    }

    func addPoint(_ clipID: UUID, time: Int64, db: Double) -> UUID? {
        var newID: UUID?
        edit { p in
            guard let i = p.clipIndex(clipID) else { return }
            let pt = GainPoint(time: max(0, min(time, p.clips[i].length)), db: db)
            p.clips[i].envelope.append(pt)
            p.clips[i].envelope.sort { $0.time < $1.time }
            p.clips[i].overrides.insert("envelope")
            newID = pt.id
        }
        if let newID { selectedPoint = newID }
        return newID
    }

    /// Ponto no tempo da agulha, com o valor atual da curva.
    func addPointAtPlayhead() {
        guard let c = selectedClip else { say("Selecione um clipe."); return }
        let local = engine.position - c.start
        guard local >= 0, local <= c.length else { say("A agulha não está sobre o clipe selecionado."); return }
        _ = addPoint(c.id, time: local, db: Gain.envelopeDB(c.envelope, at: local))
    }

    func movePointLive(_ clipID: UUID, _ pointID: UUID, time: Int64, db: Double) {
        editLive { p in
            guard let i = p.clipIndex(clipID), let k = p.clips[i].envelope.firstIndex(where: { $0.id == pointID }) else { return }
            p.clips[i].envelope[k].time = max(0, min(time, p.clips[i].length))
            p.clips[i].envelope[k].db = max(Gain.silenceDB, min(12, db))
            p.clips[i].envelope.sort { $0.time < $1.time }
            p.clips[i].overrides.insert("envelope")
        }
    }

    func setPoint(_ clipID: UUID, _ pointID: UUID, time: Int64? = nil, db: Double? = nil) {
        edit { p in
            guard let i = p.clipIndex(clipID), let k = p.clips[i].envelope.firstIndex(where: { $0.id == pointID }) else { return }
            if let time { p.clips[i].envelope[k].time = max(0, min(time, p.clips[i].length)) }
            if let db { p.clips[i].envelope[k].db = max(Gain.silenceDB, min(12, db)) }
            p.clips[i].envelope.sort { $0.time < $1.time }
            p.clips[i].overrides.insert("envelope")
        }
    }

    func deletePoint(_ clipID: UUID, _ pointID: UUID) {
        edit { p in
            guard let i = p.clipIndex(clipID) else { return }
            p.clips[i].envelope.removeAll { $0.id == pointID }
            p.clips[i].overrides.insert("envelope")
        }
        if selectedPoint == pointID { selectedPoint = nil }
    }

    func deleteSelectedPoint() {
        guard let c = selectedClip, let pt = selectedPoint else { return }
        deletePoint(c.id, pt)
    }

    func restoreOrigin(_ clipID: UUID) {
        edit { p in
            guard let i = p.clipIndex(clipID), let o = p.clips[i].origin else { return }
            p.clips[i].gainDB = o.gainDB
            p.clips[i].envelope = o.envelope
            p.clips[i].fadeIn = o.fadeIn
            p.clips[i].fadeOut = o.fadeOut
            p.clips[i].name = o.name
            p.clips[i].overrides = p.clips[i].overrides.intersection(["color"])
        }
    }

    // MARK: Roteiro (anotações no tempo)

    /// Alteração só do roteiro: vale tocando e não mexe no som (o motor não é reinstalado).
    func editNotes(_ body: (inout Project) -> Void) {
        pushUndo()
        var p = project
        body(&p)
        commitNotes(p)
    }

    private func commitNotes(_ p: Project) {
        project = p
        dirty = true
        syncHolds()
        if let n = selectedNote, !p.noteList.contains(where: { $0.id == n }) { selectedNote = nil }
        timeline?.notesDidChange()
    }

    func note(_ id: UUID) -> ShowNote? { project.noteList.first { $0.id == id } }

    /// Entrega ao motor os pontos em que a música para e espera (nenhum, se as paradas estão desligadas).
    func syncHolds() {
        holdTimes = holdsEnabled ? project.holdTimes() : []
        engine.setHolds(holdTimes)
    }

    /// Texto da espera: "⏸ Deixa · quando a Clara sai — espaço continua".
    var waitingText: String? {
        guard transport == .waiting else { return nil }
        guard let id = waitingNote, let n = note(id) else { return "⏸ Parada do roteiro — espaço continua" }
        let chip = project.noteChip(n)
        let body = [chip, n.text.isEmpty ? nil : n.text].compactMap { $0 }.joined(separator: " · ")
        return "⏸ \(body.isEmpty ? "Parada do roteiro" : body) — espaço continua"
    }

    /// Esta anotação para a música e espera? Guarda a escolha só quando difere do padrão da situação.
    func setNoteStop(_ id: UUID, _ stops: Bool) {
        guard var n = note(id) else { return }
        n.stop = stops == project.defaultStops(n) ? nil : stops
        guard n != note(id) else { return }
        editNotes { p in
            if let i = p.noteList.firstIndex(where: { $0.id == id }) { p.noteList[i] = n }
        }
    }

    func setNoteTagStops(_ id: String, _ stops: Bool) {
        guard let t = project.noteTag(id), t.isCustom, t.stopsByDefault != stops else { return }
        editNotes { $0.updateNoteTag(id, stops: stops) }
    }

    func selectNote(_ id: UUID?) {
        selectedClips = []
        selectedLink = nil
        selectedPoint = nil
        selectedNote = id
        if focusNoteText != id { focusNoteText = nil }
        timeline?.needsDisplay = true
    }

    /// Nova anotação no tempo `t`, presa à música desse ponto, e a seleciona. Sem situação, põe o
    /// cursor no texto; com situação ela já está completa e o teclado fica com a timeline
    /// (o espaço continua tocando e pausando).
    @discardableResult
    func addNote(at t: Int64, kind: NoteKind = .geral, tag: String? = nil, text: String = "") -> UUID {
        let k = project.noteTag(tag)?.kind ?? kind
        let n = project.placed(ShowNote(text: text, kind: k, tag: tag), at: min(max(0, t), max(project.duration, t)))
        editNotes { $0.noteList.append(n) }
        selectNote(n.id)
        if tag == nil && k == .geral { focusNoteText = n.id }
        return n.id
    }

    func addNoteAtPlayhead() {
        addNote(at: engine.position)
    }

    /// Troca a situação (ou só o tipo) de uma anotação.
    func setNoteSituation(_ id: UUID, kind: NoteKind, tag: String?) {
        guard var n = note(id) else { return }
        n.tag = tag
        n.kind = project.noteTag(tag)?.kind ?? kind
        guard n != note(id) else { return }
        editNotes { p in
            if let i = p.noteList.firstIndex(where: { $0.id == id }) { p.noteList[i] = n }
        }
    }

    /// Pergunta nome e tipo de uma situação nova e a cria neste espetáculo.
    func promptNewNoteTag(name prefill: String = "", kind: NoteKind = .geral) -> NoteTag? {
        var name = prefill
        var kind = kind
        var stops = kind.stopsByDefault
        var problem: String?
        while true {
            let a = NSAlert()
            a.messageText = "Nova situação"
            a.informativeText = (problem.map { $0 + "\n\n" } ?? "") + "Fica gravada neste espetáculo e aparece no menu de situações, junto das prontas."
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 84))
            let field = NSTextField(frame: NSRect(x: 0, y: 58, width: 300, height: 24))
            field.stringValue = name
            field.placeholderString = "Nome (ex.: Entrada do 9º ano)"
            let pop = NSPopUpButton(frame: NSRect(x: -2, y: 26, width: 200, height: 26), pullsDown: false)
            let stopBox = NSButton(checkboxWithTitle: "Para a música e espera o operador", target: nil, action: nil)
            stopBox.frame = NSRect(x: 0, y: 0, width: 300, height: 20)
            stopBox.state = stops ? .on : .off
            for k in NoteKind.allCases {
                pop.addItem(withTitle: k == .geral ? "Geral (sem cor)" : k.label)
                pop.lastItem?.image = SituationMenu.swatch(k)
            }
            pop.selectItem(at: NoteKind.allCases.firstIndex(of: kind) ?? 0)
            box.addSubview(field)
            box.addSubview(pop)
            box.addSubview(stopBox)
            a.accessoryView = box
            a.addButton(withTitle: "Criar")
            a.addButton(withTitle: "Cancelar")
            a.window.initialFirstResponder = field
            guard a.runModal() == .alertFirstButtonReturn else { return nil }
            name = field.stringValue.trimmingCharacters(in: .whitespaces)
            kind = NoteKind.allCases[max(0, pop.indexOfSelectedItem)]
            stops = stopBox.state == .on
            if let pr = project.noteTagNameProblem(name) {
                problem = pr
                continue
            }
            let t = NoteTag(name: name, kind: kind, stops: stops ? true : nil)
            editNotes { $0.noteTagList.append(t) }
            return t
        }
    }

    /// "Nova situação…" no menu de uma anotação: parte do texto dela e já a aplica.
    func newSituation(for id: UUID) {
        guard let n = note(id) else { return }
        guard let t = promptNewNoteTag(name: n.text, kind: n.kind) else { return }
        setNoteSituation(id, kind: t.kind, tag: t.id)
        if let cur = note(id), foldName(cur.text) == foldName(t.name) { updateNote(id, text: "") }
    }

    /// "Nova situação…" ao criar uma anotação num tempo.
    func newSituationNote(at t: Int64) {
        guard let tag = promptNewNoteTag() else { return }
        addNote(at: t, kind: tag.kind, tag: tag.id)
    }

    @discardableResult
    func renameNoteTag(_ id: String, _ name: String) -> Bool {
        if let pr = project.noteTagNameProblem(name, excluding: id) {
            NSSound.beep()
            say(pr)
            return false
        }
        editNotes { $0.updateNoteTag(id, name: name) }
        return true
    }

    func setNoteTagKind(_ id: String, _ kind: NoteKind) {
        guard project.noteTag(id)?.kind != kind else { return }
        editNotes { $0.updateNoteTag(id, kind: kind) }
    }

    func deleteNoteTag(_ id: String) {
        guard let t = project.noteTag(id), t.isCustom else { return }
        let uses = project.noteTagUses(id)
        if uses > 0 {
            let a = NSAlert()
            a.messageText = "Apagar a situação “\(t.name)”?"
            a.informativeText = "\(uses == 1 ? "1 anotação usa" : "\(uses) anotações usam") esta situação. Elas ficam com o tipo (\(t.kind.label)) e o nome vai para o texto. ⌘Z desfaz."
            a.addButton(withTitle: "Apagar")
            a.addButton(withTitle: "Cancelar")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        editNotes { $0.removeNoteTag(id) }
    }

    /// Muda texto, tipo, tempo ou a fixação. Só o tempo (ou a fixação) refaz a música de referência.
    func updateNote(_ id: UUID, text: String? = nil, kind: NoteKind? = nil, time: Int64? = nil, fixed: Bool? = nil) {
        guard let cur = note(id) else { return }
        var n = cur
        if let text { n.text = text }
        if let kind { n.kind = kind }
        if time != nil || fixed != nil {
            if let fixed { n.fixedTime = fixed ? true : nil }
            n = project.placed(n, at: time ?? project.time(of: cur))
        }
        guard n != cur else { return }
        editNotes { p in
            if let i = p.noteList.firstIndex(where: { $0.id == id }) { p.noteList[i] = n }
        }
    }

    /// Arraste na faixa do roteiro: um passo de desfazer por gesto (`beginNoteGesture`).
    func beginNoteGesture() { pushUndo() }

    func moveNoteLive(_ id: UUID, to t: Int64) {
        var p = project
        guard let i = p.noteList.firstIndex(where: { $0.id == id }) else { return }
        p.noteList[i] = p.placed(p.noteList[i], at: t)
        guard p.noteList[i] != project.noteList[i] else { return }
        commitNotes(p)
    }

    func deleteNote(_ id: UUID) {
        editNotes { $0.noteList.removeAll { $0.id == id } }
    }

    func deleteSelectedNote() {
        if let id = selectedNote { deleteNote(id) }
    }

    /// Importa um roteiro em texto (ver `ScriptText`): acrescenta ou substitui, com o aviso das linhas ignoradas.
    func importScript(text: String, source: String) {
        let parsed = ScriptText.parse(text, tags: project.allNoteTags)
        let (notes, refErrors) = ScriptText.notes(from: parsed.lines, in: project)
        let newTags = parsed.newTags.filter { t in notes.contains { $0.tag == t.id } }
        let newTagText = newTags.isEmpty ? "" : "Situação(ões) nova(s) neste espetáculo: " + newTags.map(\.name).joined(separator: ", ") + "."
        let errors = parsed.errors + refErrors
        let errorText = errors.isEmpty ? "" : "\(errors.count) linha(s) ignorada(s):\n" + errors.prefix(8).joined(separator: "\n") + (errors.count > 8 ? "\n…" : "")
        guard !notes.isEmpty else {
            let a = NSAlert()
            a.messageText = "Nenhuma anotação encontrada em \(source)."
            a.informativeText = (errorText.isEmpty ? "" : errorText + "\n\n") + "Formato: uma anotação por linha — tempo, situação (ou tipo) e texto (por exemplo, “03:09.50  Deixa  quando a Clara sai” ou “12:30 Fecha a cortina”). Tempo também como “7+00:12” (12 s depois do início da música 7)."
            a.runModal()
            return
        }
        var replace = false
        if !project.noteList.isEmpty || !errors.isEmpty || !newTags.isEmpty {
            let a = NSAlert()
            a.messageText = "Importar \(notes.count) anotação(ões) de \(source)?"
            var info = [newTagText, errorText].filter { !$0.isEmpty }.joined(separator: "\n\n")
            if !project.noteList.isEmpty {
                info += (info.isEmpty ? "" : "\n\n") + "O roteiro atual tem \(project.noteList.count) anotação(ões)."
                a.addButton(withTitle: "Acrescentar")
                a.addButton(withTitle: "Substituir")
                a.addButton(withTitle: "Cancelar")
            } else {
                a.addButton(withTitle: "Importar")
                a.addButton(withTitle: "Cancelar")
            }
            a.informativeText = info
            let r = a.runModal()
            if project.noteList.isEmpty {
                guard r == .alertFirstButtonReturn else { return }
            } else {
                guard r != .alertThirdButtonReturn else { return }
                replace = r == .alertSecondButtonReturn
            }
        }
        editNotes { p in
            p.noteTagList += newTags
            if replace { p.noteList = notes } else { p.noteList += notes }
        }
        selectNote(nil)
        say("Roteiro: \(notes.count) anotação(ões) \(replace ? "no lugar das anteriores" : "importada(s)").")
    }

    func importScriptFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text]
        panel.message = "Roteiro em texto: uma anotação por linha — tempo, situação (ou tipo) e texto."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            say("Não consegui ler o arquivo como texto (UTF-8).")
            return
        }
        importScript(text: text, source: "“\(url.lastPathComponent)”")
    }

    func pasteScript() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            say("A área de transferência não tem texto.")
            return
        }
        importScript(text: text, source: "da área de transferência")
    }

    func copyScript() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ScriptText.export(project), forType: .string)
        say("Roteiro copiado (\(project.noteList.count) anotação(ões)).")
    }

    func exportScriptFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(project.name) - roteiro.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ScriptText.export(project).write(to: url, atomically: true, encoding: .utf8)
            say("Roteiro exportado: \(url.lastPathComponent)")
        } catch {
            presentError("Não foi possível exportar o roteiro", error)
        }
    }

    // MARK: Mídias

    func relink(_ mediaID: UUID) {
        guard let m = project.media(mediaID) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Localize “\(m.fileName)”"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let info = probeMedia(url) else { say("Arquivo ilegível."); return }
        if m.frames > 0 && (info.frames != m.frames || info.channels != m.channels || info.sampleRate != m.sampleRate) {
            let a = NSAlert()
            a.messageText = "O arquivo escolhido é diferente do registrado."
            a.informativeText = "Registrado: \(m.channels) canal(is), \(Int(m.sampleRate)) Hz, \(m.frames) quadros.\nEscolhido: \(info.channels) canal(is), \(Int(info.sampleRate)) Hz, \(info.frames) quadros.\n\nUse só se for a mesma música (por exemplo, nova exportação)."
            a.addButton(withTitle: "Cancelar")
            a.addButton(withTitle: "Usar este arquivo")
            guard a.runModal() == .alertSecondButtonReturn else { return }
        }
        edit { p in
            guard let i = p.media.firstIndex(where: { $0.id == mediaID }) else { return }
            let attrs = MediaLocator.fileAttributes(url)
            p.media[i].path = url.path
            p.media[i].sampleRate = info.sampleRate
            p.media[i].channels = info.channels
            p.media[i].frames = info.frames
            p.media[i].fileSize = attrs.size
            p.media[i].modified = attrs.modified
        }
        waveforms.forget(path: url.path)
        verifyMedia()
    }

    // MARK: Seleção

    func selectClip(_ id: UUID?, extend: Bool = false) {
        selectedLink = nil
        selectedPoint = nil
        selectedNote = nil
        guard let id else { selectedClips = []; return }
        if extend {
            if selectedClips.contains(id) { selectedClips.remove(id) } else { selectedClips.insert(id) }
        } else {
            selectedClips = [id]
        }
    }

    func selectLink(_ songID: UUID) {
        selectedClips = []
        selectedPoint = nil
        selectedNote = nil
        selectedLink = songID
    }

    /// Enquadra a música inteira na vista (a reprodução não muda).
    func frameSong(_ id: UUID) {
        guard let s = project.song(id) else { return }
        let cs = s.clipIDs.compactMap { project.clip($0) }
        guard let a = cs.map(\.start).min(), let b = cs.map(\.end).max() else { return }
        selectedLink = nil
        selectedPoint = nil
        selectedNote = nil
        selectedClips = Set(s.clipIDs)
        timeline?.frame(from: project.seconds(a), to: project.seconds(b))
    }

    func selectSong(_ id: UUID) {
        guard let s = project.song(id) else { return }
        selectedLink = nil
        selectedPoint = nil
        selectedNote = nil
        selectedClips = Set(s.clipIDs)
        if let first = s.clipIDs.compactMap({ project.clip($0) }).min(by: { $0.start < $1.start }) {
            timeline?.reveal(seconds: project.seconds(first.start))
        }
    }
}

#if DEBUG
extension AppModel {
    /// Teste das teclas + e − (só na compilação de depuração, com PLAYER_TESTE_ZOOM=1): entrega
    /// cada tecla a `handleKey`, sem tomar a frente da tela, e confere o zoom, a agulha e o campo de texto.
    func selfTestZoomKeys() {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let t = timeline, let w = t.window else { print("FALHA sem timeline"); exit(1) }
        var passed = ""
        func send(_ ch: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], repeated: Bool = false) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                           isARepeat: repeated, keyCode: code) else { print("FALHA evento"); exit(1) }
            if handleKey(e) != nil { passed += ch } // não usada pelo app: segue para o campo ou o menu
        }
        var failures = 0
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        func expect(_ what: String, _ factor: Double, _ act: @escaping () -> Void) -> (@escaping () -> Void) -> Void {
            { next in
                let before = Double(t.pxPerSec), pos = self.clock.position, playing = self.isPlaying
                let px = t.x(self.project.seconds(pos))
                act()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    MainActor.assumeIsolated {
                        let got = Double(t.pxPerSec) / before, moved = abs(t.x(self.project.seconds(pos)) - px)
                        let ok = abs(got - factor) < 1e-6 && self.clock.position == pos && self.isPlaying == playing && (factor == 1 || moved < 0.5 || t.scrollSec == 0)
                        if !ok { failures += 1 }
                        print((ok ? "ok    " : "FALHA ") + what + String(format: ": fator %.4f (esperado %.4f), agulha andou %.2f pt na tela", got, factor, moved))
                        next()
                    }
                }
            }
        }
        let steps = [
            expect("⌃→ (já existia)", 1.25) { send("\u{F703}", 124, .control) },
            expect("⌃← (já existia)", 0.8) { send("\u{F702}", 123, .control) },
            expect("+ com ⇧", 1.25) { send("+", 24, .shift) },
            expect("= sem ⇧", 1.25) { send("=", 24) },
            expect("− volta", 0.8) { send("-", 27) },
            expect("− com ⇧ (_)", 0.8) { send("_", 27, .shift) },
            expect("+ do numérico", 1.25) { send("+", 69, .numericPad) },
            expect("− do numérico", 0.8) { send("-", 78, .numericPad) },
            expect("segurar + (4 repetições)", pow(1.25, 5)) { send("=", 24); for _ in 0..<4 { send("=", 24, repeated: true) } },
            expect("letra não dá zoom", 1) { send("z", 6) },
            expect("⌥+ não dá zoom", 1) { send("=", 24, .option) },
            expect("num campo de texto, digita", 1) { w.contentView?.addSubview(field); w.makeFirstResponder(field); passed = ""; send("-", 27); send("+", 24, .shift) },
        ]
        func run(_ i: Int) {
            guard i < steps.count else {
                let typed = passed == "-+"
                if !typed { failures += 1 }
                print((typed ? "ok    " : "FALHA ") + "teclas entregues ao campo: \"\(passed)\"")
                print("zoom: \(failures) falha(s)")
                exit(failures == 0 ? 0 : 1)
            }
            steps[i]({ run(i + 1) })
        }
        // Com um aviso aberto, as teclas são dele: o teste não valeria.
        if w.attachedSheet != nil { print("teste sem efeito: há um aviso aberto: \(message ?? "folha")"); exit(2) }
        t.zoomToFit()
        w.makeFirstResponder(t)
        run(0)
    }
}
#endif
