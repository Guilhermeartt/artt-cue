import Foundation
import AppKit
import UniformTypeIdentifiers
import PlayerCore

/// Fila ao vivo ("Tocar a seguir") e registro da execução.
///
/// Tocar a seguir: a música escolhida entra logo depois da que está tocando, como uma nova
/// referência ao mesmo arquivo; as seguintes andam para frente e a agulha continua para frente.
/// Vale tocando (nada antes do encaixe muda). ⌘Z desfaz com a reprodução pausada.
extension AppModel {
    /// Música dos clipes selecionados (barra do nome na timeline ou lista Sequência).
    var selectedSongID: UUID? {
        guard let c = selectedClips.first else { return nil }
        return project.song(containing: c)?.id
    }

    /// Música que soa em `pos`: a que começou por último entre as que tocam (sem as silenciadas pela agulha B).
    func playingSongID(at pos: Int64) -> UUID? {
        let silenced = silencedNow
        return songSpans.last { sp in
            sp.start <= pos && pos < sp.end
                && !(project.song(sp.songID)?.clipIDs.allSatisfy { silenced.contains($0) } ?? true)
        }?.songID
    }

    /// Música que entrou pela fila e ainda não começou.
    func isPendingInQueue(_ id: UUID) -> Bool {
        guard project.song(id)?.queuedAt != nil, let sp = songSpans.first(where: { $0.songID == id }) else { return false }
        return sp.start > engine.position
    }

    func queueSong(_ id: UUID? = nil) {
        guard let sid = id ?? selectedSongID, let src = project.song(sid) else {
            NSSound.beep()
            say("Escolha a música (barra do nome na timeline ou lista Sequência) e peça Tocar a seguir.")
            return
        }
        let pos = engine.position
        if pos >= project.duration, !project.clips.isEmpty, transport == .finished {
            say("O espetáculo já terminou: escolha um ponto na régua antes de pôr músicas na fila.")
            return
        }
        var newID: UUID?
        edit(requiresPause: false) { p in newID = LiveQueue.insert(&p, song: sid, at: pos) }
        guard let n = newID, let sp = songSpans.first(where: { $0.songID == n }) else {
            say("Não foi possível pôr \(src.name) na fila.")
            return
        }
        let after = songSpans.first { $0.start > sp.start }.flatMap { project.song($0.songID) }
        var text = "↻ \(src.name) entra a seguir, em \(Timecode.format(project.seconds(max(0, sp.start - pos)), centis: false))"
        text += after.map { ". Depois volta à ordem: \($0.queuedAt != nil ? "↻ " : "")\($0.name)." } ?? ". Depois, fim."
        say(text, seconds: 6)
        timeline?.needsDisplay = true
    }

    /// Tira da fila uma música que ainda não começou (tocando) ou qualquer uma (pausado).
    func unqueueSong(_ id: UUID? = nil) {
        guard let sid = id ?? selectedSongID, let s = project.song(sid), s.queuedAt != nil else {
            NSSound.beep()
            say("Selecione uma música que entrou pela fila (↻).")
            return
        }
        if isPlaying && !isPendingInQueue(sid) {
            NSSound.beep()
            say("↻ \(s.name) já começou. Pause para tirá-la da timeline.")
            return
        }
        keepingPlayhead { edit(requiresPause: false) { p in LiveQueue.remove(&p, songs: [sid]) } }
        say("↻ \(s.name) saiu da fila.")
    }

    /// Tira tudo o que entrou pela fila: volta à ordem desenhada.
    func restoreDesignedOrder() {
        let q = LiveQueue.queued(project)
        guard !q.isEmpty else { say("Nada entrou pela fila."); return }
        guard !isPlaying else { NSSound.beep(); say("Pause para voltar à ordem desenhada."); return }
        keepingPlayhead { edit { p in LiveQueue.remove(&p, songs: Set(q)) } }
        say(q.count == 1 ? "A música da fila saiu: voltou a ordem desenhada." : "As \(q.count) músicas da fila saíram: voltou a ordem desenhada.")
    }

    // MARK: Arrastar da lista para a timeline / remover da timeline

    /// Aplica uma mudança na ordem; tocando, só se nada que já tocou muda (sem corte).
    @discardableResult
    func editOrder(_ refusal: String, _ body: (inout Project) -> Void) -> Bool {
        var p = project
        body(&p)
        if p.mode == .sequence { p.applySequenceLayout() }
        if isPlaying && !LiveQueue.unchangedBefore(project, p, at: engine.position) {
            NSSound.beep()
            say(refusal, seconds: 6)
            return false
        }
        keepingPlayhead { edit(requiresPause: false, body) }
        return true
    }

    /// Parado, a agulha fica na mesma música e no mesmo ponto dela quando a ordem muda.
    func keepingPlayhead(_ change: () -> Void) {
        let pos = engine.position
        let at = isPlaying ? nil : songSpans.last { $0.start <= pos && pos < $0.end }
        change()
        guard let a = at, let n = songSpans.first(where: { $0.songID == a.songID }), n.start != a.start else { return }
        let (keep, jump) = (silencedNow, execBreak)
        seek(toSeconds: project.seconds(n.start + (pos - a.start)), silencing: keep)
        execBreak = jump // acompanhar a música não é um salto do operador
    }

    /// Onde a música solta em `seconds` entraria (para a marca durante o arraste).
    func dropPreview(atSeconds seconds: Double) -> (time: Double, text: String) {
        let t = LiveQueue.dropTarget(project, at: project.samples(seconds))
        let after = t.after.flatMap { project.song($0) }
        return (project.seconds(t.time), after.map { "entra depois de \($0.queuedAt != nil ? "↻ " : "")\($0.name)" } ?? "entra no começo")
    }

    /// Música arrastada da lista e solta na timeline: entra ali (nova referência ao mesmo arquivo)
    /// e as seguintes andam para frente. Durante a execução fica marcada ↻ FILA.
    func dropSong(_ id: UUID, atSeconds seconds: Double) {
        guard let src = project.song(id) else { return }
        let target = LiveQueue.dropTarget(project, at: project.samples(seconds))
        let live = isPlaying || !execution.isEmpty
        var newID: UUID?
        let ok = editOrder("Tocando, a música só entra depois da que está tocando. Solte mais à frente ou pause.") { p in
            newID = LiveQueue.insert(&p, song: id, after: target.after, queuedAt: live ? Date() : nil)
        }
        guard ok, let n = newID else { return }
        selectSong(n)
        let after = target.after.flatMap { project.song($0) }
        say("\(live ? "↻ " : "")\(src.name) entrou " + (after.map { "depois de \($0.name)" } ?? "no começo") + ". ⌘Z desfaz.", seconds: 5)
        timeline?.needsDisplay = true
    }

    /// Botão direito › Remover da timeline: tira a música e os clipes dela (o arquivo não é apagado).
    func removeFromTimeline(_ id: UUID) {
        guard let s = project.song(id) else { return }
        let ok = editOrder("Tocando, só dá para remover músicas que ainda não começaram. Pause para remover esta.") { p in
            LiveQueue.remove(&p, songs: [id])
        }
        guard ok else { return }
        selectedClips = []
        say("\(s.queuedAt != nil ? "↻ " : "")\(s.name) saiu da timeline. ⌘Z desfaz.", seconds: 5)
    }

    enum QueueSaveChoice { case designed, withQueue, cancel }

    func askSaveWithQueue(count: Int) -> QueueSaveChoice {
        let a = NSAlert()
        a.messageText = count == 1 ? "1 música entrou pela fila nesta execução." : "\(count) músicas entraram pela fila nesta execução."
        a.informativeText = "“Salvar a ordem desenhada” grava o projeto sem elas (a fila continua na tela). "
            + "“Salvar com a fila” faz da ordem tocada a nova ordem do projeto. "
            + "Para guardar um retrato do que tocou sem mexer no projeto, use Arquivo › Salvar execução…"
        a.addButton(withTitle: "Salvar a ordem desenhada")
        a.addButton(withTitle: "Cancelar")
        a.addButton(withTitle: "Salvar com a fila")
        switch a.runModal() {
        case .alertFirstButtonReturn: return .designed
        case .alertThirdButtonReturn: return .withQueue
        default: return .cancel
        }
    }

    // MARK: Registro da execução

    /// Salto pela régua ou agulha B: o trecho atual fecha e o próximo entra como "salto".
    func noteJump() {
        execBreak = true
        execQuietUntil = Date().addingTimeInterval(0.15)
    }

    func clearExecution() {
        execution = []
        executionCount = 0
        execOpen = false
        execSong = nil
        execNext = .order
        execBreak = false
    }

    /// Chamado a cada quadro do relógio: abre, estende e fecha os trechos do registro.
    func recordExecution(_ pos: Int64) {
        let now = Date()
        guard now >= execQuietUntil else { return } // logo depois de um salto a agulha ainda não chegou
        let audible = isPlaying && transport == .playing
        let sid = audible ? playingSongID(at: pos) : nil
        let forceBreak = execBreak
        execBreak = false
        if execOpen, let s0 = execSong, !execution.isEmpty {
            let i = execution.count - 1
            let start = songSpans.first { $0.songID == s0 }?.start ?? 0
            execution[i].wallEnd = now
            if sid == s0 && !forceBreak {
                execution[i].to = project.seconds(max(0, pos - start))
                return
            }
            if !audible {
                switch transport {
                case .waiting: execution[i].stop = "espera" + (waitingText.map { ": \($0)" } ?? "")
                case .finished: execution[i].stop = "fim"
                default: execution[i].stop = "pausa"
                }
            }
            execOpen = false
            execSong = nil
            execNext = audible ? (forceBreak ? .jump : .order) : .resume
        } else if forceBreak {
            execNext = .jump
        }
        guard audible, let sid, let song = project.song(sid) else { return }
        let start = songSpans.first { $0.songID == sid }?.start ?? 0
        var kind = execNext
        execNext = .order
        if kind == .order && song.queuedAt != nil { kind = .queue }
        execution.append(ExecutionEntry(song: song.name, number: designedNumber(of: sid), queued: song.queuedAt != nil,
                                        entry: kind, wallStart: now, from: project.seconds(max(0, pos - start))))
        executionCount = execution.count
        execOpen = true
        execSong = sid
    }

    /// Número da música na ordem desenhada (a da fila leva o número da original).
    func designedNumber(of id: UUID) -> Int? {
        let designed = songSpans.filter { project.song($0.songID)?.queuedAt == nil }
        if let i = designed.firstIndex(where: { $0.songID == id }) { return i + 1 }
        guard let s = project.song(id), let c = s.clipIDs.first.flatMap({ project.clip($0) }) else { return nil }
        return designed.firstIndex { sp in
            guard let o = project.song(sp.songID), let oc = o.clipIDs.first.flatMap({ project.clip($0) }) else { return false }
            return oc.mediaID == c.mediaID && oc.sourceIn == c.sourceIn
        }.map { $0 + 1 }
    }

    /// Arquivo › Salvar execução…: o projeto como tocou (com a fila marcada ↻) e, ao lado,
    /// o registro em texto (horas, trechos, entradas e paradas). O projeto aberto não muda.
    func saveExecution() {
        recordExecution(engine.position)
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_BR")
        f.dateFormat = "dd-MM-yyyy HH'h'mm"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ProjectStore.fileExtension) ?? .json]
        panel.nameFieldStringValue = "\(project.name) - execução \(f.string(from: Date())).\(ProjectStore.fileExtension)"
        if let dir = fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        panel.message = "Guarda a timeline como tocou e, ao lado, o registro da execução em texto (.txt)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var snap = project
            snap.name = url.deletingPathExtension().lastPathComponent
            _ = try ProjectStore.save(snap, to: url)
            let txt = url.deletingPathExtension().appendingPathExtension("txt")
            try ExecutionReport.text(project: project, entries: execution)
                .write(to: txt, atomically: true, encoding: .utf8)
            say("Execução salva: \(url.lastPathComponent) e o registro \(txt.lastPathComponent).", seconds: 8)
        } catch {
            presentError("Não foi possível salvar a execução.", error)
        }
    }

    func clearExecutionCommand() {
        clearExecution()
        say("Registro da execução limpo. O próximo play começa um novo.")
    }
}
