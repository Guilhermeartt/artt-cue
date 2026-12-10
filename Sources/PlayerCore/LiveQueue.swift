import Foundation

/// Fila ao vivo ("Tocar a seguir"): durante a execução, encaixa uma música do espetáculo logo
/// depois da que está tocando. O que entra é uma nova referência ao mesmo arquivo de áudio (novos
/// clipes apontando para a mesma mídia, sem copiar o arquivo); as músicas seguintes andam para frente
/// na timeline e a agulha continua para frente. Nada antes do ponto de encaixe muda, então a
/// música que toca segue sem corte.
///
/// Quem entrou pela fila fica marcado (`Song.queuedAt`): dá para tirá-la antes de começar,
/// voltar à ordem desenhada ou salvar a execução como ficou.
public enum LiveQueue {
    public struct Span: Equatable {
        public var songID: UUID
        public var start: SampleTime
        public var end: SampleTime
    }

    /// Extensão de cada música na timeline, em ordem de início.
    public static func spans(_ p: Project) -> [Span] {
        p.songs.compactMap { s -> Span? in
            let cs = s.clipIDs.compactMap { p.clip($0) }
            guard let a = cs.map(\.start).min(), let b = cs.map(\.end).max() else { return nil }
            return Span(songID: s.id, start: a, end: b)
        }.sorted { $0.start < $1.start }
    }

    /// Música depois da qual a próxima da fila entra, com a agulha em `t`:
    /// a que está tocando (a que começou por último entre as que soam) ou, num intervalo,
    /// a que acabou de tocar; depois dela, as que já entraram pela fila e ainda não começaram
    /// (a fila respeita a ordem em que foi pedida). Nil: antes da primeira música.
    public static func anchor(_ p: Project, at t: SampleTime) -> UUID? {
        let sp = spans(p)
        var idx = sp.lastIndex { $0.start <= t && t < $0.end } ?? sp.lastIndex { $0.start <= t }
        var i = (idx ?? -1) + 1
        while i < sp.count, sp[i].start > t, p.song(sp[i].songID)?.queuedAt != nil {
            idx = i
            i += 1
        }
        return idx.map { sp[$0].songID }
    }

    /// Encaixa uma referência da música `songID` depois da música que toca em `t`.
    /// Devolve o id da música nova, ou nil se não há o que encaixar.
    @discardableResult
    public static func insert(_ p: inout Project, song songID: UUID, at t: SampleTime, now: Date = Date()) -> UUID? {
        insert(&p, song: songID, after: anchor(p, at: t), queuedAt: now)
    }

    /// Onde entra uma música solta na timeline no tempo `t`: na primeira metade de uma música,
    /// antes dela; na segunda metade, depois; num intervalo, depois da que acabou.
    /// `after` é a música depois da qual ela entra (nil: no começo); `time`, onde ela começaria.
    public static func dropTarget(_ p: Project, at t: SampleTime) -> (after: UUID?, time: SampleTime) {
        let sp = spans(p)
        guard !sp.isEmpty else { return (nil, 0) }
        var after: Int?
        if let i = sp.lastIndex(where: { $0.start <= t && t < $0.end }) {
            after = t < (sp[i].start + sp[i].end) / 2 ? (i > 0 ? i - 1 : nil) : i
        } else {
            after = sp.lastIndex { $0.start <= t }
        }
        let time: SampleTime
        if let a = after {
            time = a + 1 < sp.count ? max(sp[a + 1].start, p.mode == .imported ? sp[a].end : sp[a + 1].start) : sp[a].end
        } else {
            time = sp[0].start
        }
        return (after.map { sp[$0].songID }, time)
    }

    /// Encaixa uma referência da música `songID` depois da música `anchorID` (nil: no começo);
    /// as seguintes andam para frente. `queuedAt` marca como fila (nil: entra na ordem).
    @discardableResult
    public static func insert(_ p: inout Project, song songID: UUID, after anchorID: UUID?, queuedAt: Date?) -> UUID? {
        guard let src = p.song(songID) else { return nil }
        let srcClips = src.clipIDs.compactMap { p.clip($0) }.sorted { $0.start < $1.start }
        guard let srcStart = srcClips.first?.start, let srcEnd = srcClips.map(\.end).max() else { return nil }

        var song = Song(name: src.name, color: src.color, clipIDs: [])
        song.queuedAt = queuedAt
        func copy(_ c: Clip, start: SampleTime) -> Clip {
            var n = c
            n.id = UUID()
            n.start = start
            n.origin = nil // não é da sessão do Audition: "Atualizar do Audition" não mexe nela
            return n
        }

        switch p.mode {
        case .sequence:
            let at = anchorID.flatMap { p.songIndex($0) }.map { $0 + 1 } ?? 0
            // No modo sequência só o clipe principal entra no cálculo das posições.
            guard let main = srcClips.first(where: { $0.id == src.clipIDs.first }) ?? srcClips.first else { return nil }
            let c = copy(main, start: 0)
            p.clips.append(c)
            song.clipIDs = [c.id]
            p.songs.insert(song, at: at)
            // A ligação de saída da música anterior continua a mesma (agora leva à que entrou) e a
            // que entrou leva à seguinte do mesmo jeito: o espetáculo segue com as transições desenhadas.
            if at + 1 < p.songs.count {
                let l = anchorID.flatMap { p.link(from: $0) } ?? Link(fromSongID: song.id)
                p.links.append(Link(fromSongID: song.id, kind: l.kind, duration: l.duration))
            }
            p.applySequenceLayout()

        case .imported:
            let sp = spans(p)
            let ai = anchorID.flatMap { id in sp.firstIndex { $0.songID == id } }
            let anchorEnd = ai.map { sp[$0].end }
            let nextStart = ai.map { i in i + 1 < sp.count ? sp[i + 1].start : nil } ?? sp.first?.start
            let length = srcEnd - srcStart
            let copyStart: SampleTime
            var shift: SampleTime = 0
            if let ns = nextStart {
                // Entra onde a próxima entraria; se a atual ainda soa ali (crossfade), depois que ela acaba.
                copyStart = max(ns, anchorEnd ?? ns)
                let gap = max(0, ns - (anchorEnd ?? ns))
                shift = (copyStart - ns) + length + gap
                let keep = Set(ai.map { i in sp[...i].flatMap { p.song($0.songID)?.clipIDs ?? [] } } ?? [])
                for i in p.clips.indices where p.clips[i].start >= ns && !keep.contains(p.clips[i].id) {
                    p.clips[i].start += shift
                }
            } else {
                copyStart = anchorEnd ?? 0
            }
            for c in srcClips {
                let n = copy(c, start: copyStart + (c.start - srcStart))
                p.clips.append(n)
                song.clipIDs.append(n.id)
            }
            song.queueShift = shift
            let at = anchorID.flatMap { p.songIndex($0) }.map { $0 + 1 } ?? 0
            p.songs.insert(song, at: at)
        }
        return song.id
    }

    /// Tira músicas da timeline com os clipes delas. Sequência: as seguintes fecham o espaço.
    /// Sessão importada: a que entrou por encaixe desfaz o deslocamento; as outras deixam o espaço.
    public static func remove(_ p: inout Project, songs ids: Set<UUID>) {
        // Da última para a primeira: cada uma desfaz só o seu deslocamento.
        let order = spans(p).filter { ids.contains($0.songID) }.reversed()
        for sp in order {
            guard let s = p.song(sp.songID) else { continue }
            let clipIDs = Set(s.clipIDs)
            p.clips.removeAll { clipIDs.contains($0.id) }
            p.songs.removeAll { $0.id == s.id }
            p.links.removeAll { $0.fromSongID == s.id }
            if p.mode == .imported, let shift = s.queueShift, shift > 0 {
                for i in p.clips.indices where p.clips[i].start >= sp.end { p.clips[i].start -= shift }
            }
        }
        let used = Set(p.clips.map(\.mediaID))
        p.media.removeAll { !used.contains($0.id) }
        p.applySequenceLayout()
    }

    /// Nada que já tocou até `pos` mudou (pode aplicar com a música tocando, sem corte).
    public static func unchangedBefore(_ old: Project, _ new: Project, at pos: SampleTime) -> Bool {
        for c in old.clips where c.start <= pos {
            guard let n = new.clip(c.id), n.start == c.start, n.length == c.length, n.sourceIn == c.sourceIn,
                  n.fadeIn == c.fadeIn, n.fadeOut == c.fadeOut, n.gainDB == c.gainDB, n.muted == c.muted else { return false }
        }
        return !new.clips.contains { n in n.start <= pos && old.clip(n.id) == nil }
    }

    /// Músicas que entraram pela fila.
    public static func queued(_ p: Project) -> [UUID] {
        p.songs.filter { $0.queuedAt != nil }.map(\.id)
    }

    /// A ordem desenhada: o projeto sem o que entrou pela fila.
    public static func designed(_ p: Project) -> Project {
        var copy = p
        remove(&copy, songs: Set(queued(p)))
        return copy
    }

    /// Torna a execução a nova ordem desenhada (as marcas de fila saem).
    public static func adoptingQueue(_ p: Project) -> Project {
        var copy = p
        for i in copy.songs.indices {
            copy.songs[i].queuedAt = nil
            copy.songs[i].queueShift = nil
        }
        return copy
    }
}

// MARK: - Registro da execução

/// O que tocou, na ordem em que tocou, com as horas do relógio. Guardado só durante a sessão;
/// sai em texto com "Salvar execução…".
public struct ExecutionEntry: Equatable, Sendable {
    public enum Entry: String, Sendable {
        case order = "ordem"
        case queue = "fila"
        case jump = "salto"
        case resume = "continua"
    }
    public var song: String
    public var number: Int?
    public var queued: Bool
    public var entry: Entry
    public var wallStart: Date
    public var wallEnd: Date
    /// Trecho da música que tocou (segundos desde o início dela).
    public var from: Double
    public var to: Double
    /// Por que parou ("pausa", "espera: Deixa"…), se parou.
    public var stop: String?

    public init(song: String, number: Int?, queued: Bool, entry: Entry, wallStart: Date, from: Double) {
        self.song = song
        self.number = number
        self.queued = queued
        self.entry = entry
        self.wallStart = wallStart
        self.wallEnd = wallStart
        self.from = from
        self.to = from
    }
}

public enum ExecutionReport {
    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_BR")
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }

    static func mmss(_ s: Double) -> String {
        let t = Int(max(0, s).rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
    }

    /// Texto do registro: uma linha por trecho, separada por tabulação (abre em planilha).
    public static func text(project: Project, entries: [ExecutionEntry]) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "pt_BR")
        day.dateFormat = "dd/MM/yyyy"
        var out = "# Execução de \(project.name)"
        if let first = entries.first { out += " em \(day.string(from: first.wallStart))" }
        out += "\n# Ordem que tocou (as músicas da fila marcadas com ↻).\n"
        out += "hora\tfim\tnº\tmúsica\ttrecho\tduração\tentrada\tparou\n"
        for e in entries {
            let name = (e.queued ? "↻ " : "") + e.song
            out += [clock(e.wallStart), clock(e.wallEnd), e.number.map(String.init) ?? "",
                    name, "\(mmss(e.from)) → \(mmss(e.to))", mmss(e.wallEnd.timeIntervalSince(e.wallStart)),
                    e.entry.rawValue, e.stop ?? ""].joined(separator: "\t") + "\n"
        }
        if let a = entries.first?.wallStart, let b = entries.last?.wallEnd {
            let played = entries.reduce(0) { $0 + $1.wallEnd.timeIntervalSince($1.wallStart) }
            out += "\n# Do primeiro play ao fim: \(mmss(b.timeIntervalSince(a))) · música tocando: \(mmss(played))\n"
        }
        let q = project.songs.filter { $0.queuedAt != nil }
        if !q.isEmpty {
            out += "# Entraram pela fila: " + q.map { s in
                "\(s.name) (pedida às \(clock(s.queuedAt!)))"
            }.joined(separator: ", ") + "\n"
        }
        out += "\n# Ordem final na timeline\n"
        for (i, s) in spans(project).enumerated() {
            guard let song = project.song(s.songID) else { continue }
            out += "\(i + 1)\t\(mmss(project.seconds(s.start)))\t\(song.queuedAt != nil ? "↻ " : "")\(song.name)\n"
        }
        return out
    }

    static func spans(_ p: Project) -> [LiveQueue.Span] { LiveQueue.spans(p) }
}
