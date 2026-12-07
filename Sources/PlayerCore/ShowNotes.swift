import Foundation

// Roteiro do espetáculo: anotações no tempo (luz, cortina, cenário, pausa…) que seguem a
// timeline como uma legenda. Cada anotação fica presa à música em que cai, para andar junto
// quando a ordem, as pausas ou os crossfades mudam; sem música, fica no tempo do espetáculo.
// Nesta etapa as anotações só informam: ainda não mexem na reprodução.

/// Tipo (categoria) da anotação: dá a cor e agrupa as situações. Ao ler um arquivo com um tipo
/// desconhecido (de uma versão futura), vira "geral".
public enum NoteKind: String, Codable, CaseIterable, Sendable {
    case musica, cortina, luz, cenario, elenco, som, efeito, pausa, inicio, geral

    public var label: String {
        switch self {
        case .musica: return "Música"
        case .cortina: return "Cortina"
        case .luz: return "Luz"
        case .cenario: return "Cenário"
        case .elenco: return "Elenco"
        case .som: return "Som"
        case .efeito: return "Efeito"
        case .pausa: return "Pausa"
        case .inicio: return "Início"
        case .geral: return "Geral"
        }
    }

    /// Título do grupo nos menus de situações.
    public var groupTitle: String {
        switch self {
        case .musica: return "Música (operação)"
        case .som: return "Som e microfone"
        case .inicio: return "Início e fim"
        case .geral: return "Livre"
        default: return label
        }
    }

    /// Matiz em graus (0–360); -1 = neutro.
    public var hue: Double {
        switch self {
        case .musica: return 212
        case .cortina: return 356
        case .luz: return 50
        case .cenario: return 265
        case .elenco: return 300
        case .som: return 178
        case .efeito: return 88
        case .pausa: return 28
        case .inicio: return 135
        case .geral: return -1
        }
    }

    /// Anotação só com o tipo: "Pausa" para a música e espera o operador; os outros só informam.
    public var stopsByDefault: Bool { self == .pausa }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = NoteKind(rawValue: raw) ?? .geral
    }

    /// Aceita o nome com ou sem acento e em qualquer caixa ("Cenário", "cenario", "LUZ").
    public static func parse(_ s: String) -> NoteKind? {
        let k = foldName(s)
        if let v = NoteKind(rawValue: k) { return v }
        if let v = allCases.first(where: { foldName($0.label) == k || foldName($0.groupTitle) == k }) { return v }
        switch k {
        case "iluminacao", "luzes": return .luz
        case "cortinas", "pano": return .cortina
        case "cena", "cenarios": return .cenario
        case "musicas", "operacao", "trilha": return .musica
        case "audio", "microfone", "mic": return .som
        case "bailarinos", "atores", "pessoas": return .elenco
        case "efeitos", "fx", "efeitos especiais": return .efeito
        case "pausas", "espera": return .pausa
        case "comeco", "abertura", "fim": return .inicio
        case "livre", "anotacao", "nota", "outro", "outra": return .geral
        default: return nil
        }
    }
}

/// Forma de comparar nomes: sem acento, sem caixa, "1º" = "1o", espaços simples, sem
/// pontuação nas pontas.
public func foldName(_ s: String) -> String {
    let t = s.replacingOccurrences(of: "º", with: "o").replacingOccurrences(of: "ª", with: "a")
        .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "pt_BR"))
        .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":—–-.")))
    return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

/// Situação: uma ocorrência com nome, como "Deixa", "Música direto" ou "Troca de cortina".
/// Há as prontas (catálogo do app) e as criadas no espetáculo (`Project.noteTags`).
public struct NoteTag: Codable, Equatable, Identifiable, Sendable {
    /// Catálogo: identificador fixo ("deixa"); do espetáculo: "p-…".
    public var id: String
    public var name: String
    public var kind: NoteKind
    /// Só nas do espetáculo: para a música e espera o operador (nas prontas vale o padrão do catálogo).
    public var stops: Bool?

    public init(id: String = "p-" + UUID().uuidString.lowercased(), name: String, kind: NoteKind, stops: Bool? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.stops = stops
    }

    /// Ao chegar nela, a música para e espera o operador (padrão da situação).
    public var stopsByDefault: Bool { stops ?? NoteTag.stoppingIDs.contains(id) }

    /// Prontas que param a música e esperam o operador.
    static let stoppingIDs: Set<String> = ["deixa", "fecha-cortina", "troca-cortina", "troca-cenario",
                                           "intervalo", "aplausos", "espera-apresentador"]

    /// Criada no espetáculo (não faz parte do catálogo).
    public var isCustom: Bool { NoteTag.catalogIndex[id] == nil }
    /// Explicação curta (só nas prontas).
    public var hint: String? { NoteTag.catalogIndex[id].map { NoteTag.table[$0].hint }.flatMap { $0.isEmpty ? nil : $0 } }

    private typealias Entry = (id: String, name: String, kind: NoteKind, hint: String, aliases: [String])

    /// Situações prontas, na ordem dos menus. Os identificadores ficam gravados nos projetos: não mudar.
    private static let table: [Entry] = [
        ("posiciona", "Posiciona a música", .musica, "Deixa a próxima música pronta, esperando a deixa para soltar.",
         ["posiciona", "posicionar", "posiciona para soltar a musica", "posiciona para soltar", "prepara a musica", "standby", "stand by", "stand-by", "atencao"]),
        ("deixa", "Deixa", .musica, "O sinal combinado (fala, gesto, entrada) para soltar a música: ação do operador.",
         ["solta a musica", "soltar a musica", "go"]),
        ("musica-direto", "Música direto", .musica, "A música seguinte entra direto, sem esperar deixa.",
         ["direto", "segue", "segue direto", "emenda", "musica direta"]),
        ("musica-fundo", "Música de fundo", .musica, "Música baixa por baixo de fala ou movimentação (BG).", ["bg", "fundo", "trilha de fundo"]),
        ("fade-out", "Fade out", .musica, "Abaixa a música aos poucos até sumir.", ["fade", "fadeout"]),
        ("corta-musica", "Corta a música", .musica, "Para a música de uma vez.", ["corta", "corte seco", "para a musica"]),
        ("sobe-volume", "Sobe o volume", .musica, "", ["sobe", "aumenta o volume"]),
        ("baixa-volume", "Baixa o volume", .musica, "", ["baixa", "abaixa o volume", "diminui o volume"]),

        ("abre-cortina", "Abre a cortina", .cortina, "", ["abre cortina", "abrir a cortina", "abre o pano", "abrem as cortinas"]),
        ("fecha-cortina", "Fecha a cortina", .cortina, "", ["fecha cortina", "fechar a cortina", "fecha o pano", "fecham as cortinas"]),
        ("troca-cortina", "Troca de cortina", .cortina, "Muda a cortina ou o fundo (rotunda, bambolina).", ["troca cortina", "trocar a cortina"]),

        ("blecaute", "Blecaute", .luz, "Apaga toda a luz do palco.", ["blackout", "black out", "black", "apaga tudo"]),
        ("luz-geral", "Luz geral", .luz, "", ["geral de luz", "acende geral"]),
        ("muda-luz", "Muda a luz", .luz, "Troca de cena de luz (cor, intensidade, desenho).", ["troca de luz", "cena de luz", "muda luz"]),
        ("foco", "Foco / pino", .luz, "Luz fechada num ponto ou numa pessoa.", ["foco", "pino", "spot"]),
        ("seguidor", "Seguidor", .luz, "O canhão seguidor acompanha alguém.", ["canhao", "canhao seguidor"]),
        ("apaga-plateia", "Apaga a plateia", .luz, "", ["apaga plateia", "luz da plateia apaga"]),
        ("acende-plateia", "Acende a plateia", .luz, "", ["acende plateia", "luz da plateia acende"]),

        ("troca-cenario", "Troca de cenário", .cenario, "", ["troca cenario", "muda o cenario", "mudanca de cenario"]),
        ("entra-cenario", "Entra cenário / objeto", .cenario, "", ["entra cenario", "entra objeto", "entra elemento"]),
        ("sai-cenario", "Sai cenário / objeto", .cenario, "", ["sai cenario", "sai objeto", "sai elemento"]),

        ("posicao", "Posição / marcação", .elenco, "Elenco no lugar marcado antes de começar.", ["posicao", "marcacao", "em posicao", "nas marcas"]),
        ("entrada", "Entrada em cena", .elenco, "", ["entrada", "entra em cena", "entram"]),
        ("saida", "Saída de cena", .elenco, "", ["saida", "sai de cena", "saem"]),
        ("troca-figurino", "Troca de figurino", .elenco, "", ["figurino", "troca de roupa"]),
        ("agradecimento", "Agradecimento", .elenco, "O elenco agradece ao público.", ["agradecimentos", "reverencia"]),

        ("abre-microfone", "Abre o microfone", .som, "", ["abre microfone", "abre o mic", "liga o microfone"]),
        ("fecha-microfone", "Fecha o microfone", .som, "", ["fecha microfone", "fecha o mic", "desliga o microfone"]),
        ("locucao", "Locução / apresentador", .som, "Fala ao microfone (apresentação, aviso, homenagem).", ["locucao", "apresentador", "apresentadora", "fala do apresentador"]),
        ("efeito-sonoro", "Efeito sonoro", .som, "", ["efeito de som", "sonoplastia"]),

        ("fumaca", "Fumaça / gelo seco", .efeito, "", ["fumaca", "gelo seco", "maquina de fumaca"]),
        ("neve", "Neve", .efeito, "Neve cenográfica (papel ou espuma).", ["neve cenografica"]),
        ("confete", "Confete / papel picado", .efeito, "", ["confete", "papel picado", "chuva de papel"]),
        ("projecao", "Projeção / vídeo", .efeito, "", ["projecao", "video", "telao"]),

        ("intervalo", "Intervalo", .pausa, "Pausa longa do espetáculo.", []),
        ("aplausos", "Aplausos", .pausa, "Espera os aplausos antes de seguir.", ["aplauso"]),
        ("espera-apresentador", "Espera o apresentador", .pausa, "Só segue depois da fala.", ["espera a fala", "aguarda o apresentador"]),

        ("sinal-1", "1º sinal", .inicio, "", ["primeiro sinal", "1 sinal"]),
        ("sinal-2", "2º sinal", .inicio, "", ["segundo sinal", "2 sinal"]),
        ("sinal-3", "3º sinal", .inicio, "Último aviso: o espetáculo vai começar.", ["terceiro sinal", "3 sinal"]),
        ("inicio-espetaculo", "Início do espetáculo", .inicio, "", ["comeca o espetaculo", "abertura do espetaculo"]),
        ("fim-espetaculo", "Fim do espetáculo", .inicio, "", ["encerramento", "final"]),
    ]

    private static let catalogIndex: [String: Int] = Dictionary(uniqueKeysWithValues: table.enumerated().map { ($0.element.id, $0.offset) })

    /// Situações prontas, na ordem dos menus.
    public static let catalog: [NoteTag] = table.map { NoteTag(id: $0.id, name: $0.name, kind: $0.kind) }

    /// Procura pelo nome exato (sem acento nem caixa): primeiro as do espetáculo, depois as prontas.
    public static func matchName(_ s: String, in tags: [NoteTag]) -> NoteTag? {
        let k = foldName(s)
        guard !k.isEmpty else { return nil }
        let ordered = tags.filter(\.isCustom) + tags.filter { !$0.isCustom }
        return ordered.first { foldName($0.name) == k }
    }

    /// Nome, identificador ou outro jeito de dizer ("blackout", "stand by", "segue").
    public static func match(_ s: String, in tags: [NoteTag]) -> NoteTag? {
        if let t = matchName(s, in: tags) { return t }
        let k = foldName(s)
        guard !k.isEmpty else { return nil }
        return tags.first { t in
            guard let i = catalogIndex[t.id] else { return false }
            return t.id == k || table[i].aliases.contains { foldName($0) == k }
        }
    }
}

public struct ShowNote: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var text: String
    public var kind: NoteKind
    /// Música de referência. Sem ela, `offset` é o tempo absoluto na timeline.
    public var songID: UUID?
    /// Com `songID`: amostras desde o início da música (pode ser negativo). Sem: tempo absoluto.
    public var offset: SampleTime
    /// Escolha do usuário: fica no tempo do espetáculo e não acompanha a música.
    public var fixedTime: Bool?
    /// Situação (pronta ou do espetáculo); sem ela, vale só o tipo. O tipo acompanha o da situação.
    public var tag: String?
    /// Escolha desta anotação sobre parar e esperar o operador; nil = o padrão da situação.
    public var stop: Bool?

    public init(text: String, kind: NoteKind = .geral, tag: String? = nil, songID: UUID? = nil, offset: SampleTime = 0) {
        self.text = text
        self.kind = kind
        self.tag = tag
        self.songID = songID
        self.offset = offset
    }
}

extension Project {
    /// Anotações do roteiro (ausente no arquivo quando vazio, para projetos antigos abrirem iguais).
    public var noteList: [ShowNote] {
        get { notes ?? [] }
        set { notes = newValue.isEmpty ? nil : newValue }
    }

    /// Situações criadas neste espetáculo (ausente no arquivo quando vazio).
    public var noteTagList: [NoteTag] {
        get { noteTags ?? [] }
        set { noteTags = newValue.isEmpty ? nil : newValue }
    }

    /// Prontas e do espetáculo, na ordem dos menus.
    public var allNoteTags: [NoteTag] { NoteTag.catalog + noteTagList }

    public func noteTag(_ id: String?) -> NoteTag? {
        guard let id else { return nil }
        return noteTagList.first { $0.id == id } ?? NoteTag.catalog.first { $0.id == id }
    }

    /// O que vai na etiqueta antes do texto: o nome da situação ou, sem ela, o tipo (nada para "geral").
    public func noteChip(_ n: ShowNote) -> String? {
        if let t = noteTag(n.tag) { return t.name }
        return n.kind == .geral ? nil : n.kind.label
    }

    /// Padrão da situação (ou do tipo) para parar a música e esperar o operador.
    public func defaultStops(_ n: ShowNote) -> Bool {
        if let t = noteTag(n.tag) { return t.stopsByDefault }
        return n.kind.stopsByDefault
    }

    /// Ao chegar nesta anotação, a música para e espera o operador.
    public func noteStops(_ n: ShowNote) -> Bool { n.stop ?? defaultStops(n) }

    /// Paradas do roteiro: tempos (em ordem, sem repetir) das anotações que param a música.
    public func holdTimes() -> [SampleTime] {
        Array(Set(timedNotes().filter { noteStops($0.note) }.map(\.time))).sorted()
    }

    /// Por que este nome não serve para uma situação nova (vazio, repetido ou igual a um tipo); nil = serve.
    public func noteTagNameProblem(_ name: String, excluding id: String? = nil) -> String? {
        let k = foldName(name)
        if k.isEmpty { return "Dê um nome à situação." }
        if NoteKind.allCases.contains(where: { foldName($0.label) == k || $0.rawValue == k }) { return "“\(name)” já é um tipo." }
        if let t = allNoteTags.first(where: { $0.id != id && foldName($0.name) == k }) {
            return t.isCustom ? "Já existe a situação “\(t.name)” neste espetáculo." : "“\(t.name)” já é uma situação pronta."
        }
        return nil
    }

    public func noteTagUses(_ id: String) -> Int { noteList.filter { $0.tag == id }.count }

    /// Muda nome ou tipo de uma situação do espetáculo; as anotações dela trocam de cor junto.
    public mutating func updateNoteTag(_ id: String, name: String? = nil, kind: NoteKind? = nil, stops: Bool? = nil) {
        guard let i = noteTagList.firstIndex(where: { $0.id == id }) else { return }
        var list = noteTagList
        if let name { list[i].name = name.trimmingCharacters(in: .whitespaces) }
        if let stops { list[i].stops = stops ? true : nil }
        if let kind {
            list[i].kind = kind
            noteList = noteList.map { var n = $0; if n.tag == id { n.kind = kind }; return n }
        }
        noteTagList = list
    }

    /// Apaga uma situação do espetáculo: as anotações dela ficam com o tipo e levam o nome para o texto.
    public mutating func removeNoteTag(_ id: String) {
        guard let t = noteTagList.first(where: { $0.id == id }) else { return }
        noteList = noteList.map { n in
            guard n.tag == id else { return n }
            var m = n
            m.tag = nil
            m.text = n.text.isEmpty ? t.name : "\(t.name) — \(n.text)"
            return m
        }
        noteTagList.removeAll { $0.id == id }
    }

    /// Início de uma música: o começo do seu primeiro clipe.
    public func songStart(_ id: UUID) -> SampleTime? {
        song(id)?.clipIDs.compactMap { clip($0)?.start }.min()
    }

    /// Tempo absoluto da anotação na timeline.
    public func time(of n: ShowNote) -> SampleTime {
        if let s = n.songID, let start = songStart(s) { return start + n.offset }
        return n.offset
    }

    /// Música de referência para um tempo: a última que começou até ali (a pausa depois de
    /// uma música é dela). Antes da primeira música, nenhuma.
    public func anchorSong(at t: SampleTime) -> UUID? {
        var best: (UUID, SampleTime)?
        for s in songs {
            guard let start = songStart(s.id), start <= t else { continue }
            if best == nil || start >= best!.1 { best = (s.id, start) }
        }
        return best?.0
    }

    /// Põe a anotação no tempo `t`, presa à música desse ponto (ou fixa no tempo, se ela foi marcada assim).
    public func placed(_ note: ShowNote, at t: SampleTime) -> ShowNote {
        var n = note
        let t = max(0, t)
        if n.fixedTime != true, let s = anchorSong(at: t), let start = songStart(s) {
            n.songID = s
            n.offset = t - start
        } else {
            n.songID = nil
            n.offset = t
        }
        return n
    }

    /// Anotações com o tempo absoluto, em ordem de tempo (empate: ordem de criação).
    public func timedNotes() -> [(note: ShowNote, time: SampleTime)] {
        noteList.enumerated()
            .map { (i: $0.offset, note: $0.element, time: time(of: $0.element)) }
            .sorted { $0.time != $1.time ? $0.time < $1.time : $0.i < $1.i }
            .map { (note: $0.note, time: $0.time) }
    }

    /// Depois de uma mudança: anotação presa a uma música que deixou de existir fica fixa no
    /// tempo que tinha antes (nada some nem pula para o início).
    public mutating func reanchorNotes(previous: Project) {
        guard var list = notes else { return }
        var changed = false
        for i in list.indices {
            guard let s = list[i].songID, songStart(s) == nil else { continue }
            list[i].offset = previous.time(of: list[i])
            list[i].songID = nil
            changed = true
        }
        if changed { notes = list }
    }
}

// MARK: - Texto do roteiro (importar e exportar)

/// Roteiro em texto simples, uma anotação por linha, para escrever à mão, trocar com a IA ou
/// guardar fora do projeto. Colunas separadas por tabulação:
///
///     tempo  [música]  situação  texto
///
/// - tempo: `mm:ss`, `mm:ss.cc`, `h:mm:ss` ou segundos; também `7+00:12` (12 s depois do
///   início da música 7) e `7-00:02` (2 s antes).
/// - música (opcional, na exportação): a mesma referência `N+mm:ss.cc`; tem prioridade sobre o tempo.
/// - situação: uma pronta ("Deixa", "Música direto", "Fecha a cortina"…), uma do espetáculo,
///   ou só o tipo (luz, cortina, cenário…). O texto pode ficar vazio quando há situação.
/// Sem tabulação, vale `tempo situação texto` separado por espaços ("12:30 Deixa: quando a Clara sai").
/// Linhas com `#` são comentário. `situação: Nome = tipo` cria uma situação do espetáculo
/// (`= tipo (para)`: ela para a música e espera o operador). Depois da situação, "(para)" ou
/// "(segue)" muda só aquela anotação ("12:30 Fecha a cortina (segue)").
public enum ScriptText {
    public struct Line: Equatable, Sendable {
        public var seconds: Double?
        public var songNumber: Int?
        public var songOffset: Double?
        public var kind: NoteKind
        public var tag: String?
        public var text: String
        /// "(para)" ou "(segue)" depois da situação: escolha desta anotação.
        public var stop: Bool?
    }

    public struct ParseResult: Sendable {
        public var lines: [Line] = []
        public var errors: [String] = []
        /// Situações definidas no texto que ainda não existem (criar no espetáculo ao importar).
        public var newTags: [NoteTag] = []
    }

    /// "12", "12.5", "3:09", "03:09.50", "1:02:03", vírgula também como decimal; "−" aceito.
    public static func parseTime(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        var sign = 1.0
        if t.hasPrefix("-") || t.hasPrefix("−") { sign = -1; t.removeFirst() }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (i, p) in parts.enumerated() {
            guard !p.isEmpty, let v = Double(p), v >= 0 else { return nil }
            if i < parts.count - 1 && v != v.rounded() { return nil }
            if i > 0 && v >= 60 { return nil }
            total = total * 60 + v
        }
        return sign * total
    }

    /// "7+00:12" → (7, 12); "7-2" → (7, -2).
    public static func parseSongRef(_ s: String) -> (Int, Double)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let r = t.firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "−" }), r != t.startIndex else { return nil }
        guard let n = Int(t[..<r].trimmingCharacters(in: .whitespaces)), n >= 1 else { return nil }
        guard let v = parseTime(String(t[t.index(after: r)...])), v >= 0 else { return nil }
        return (n, t[r] == "+" ? v : -v)
    }

    private enum Resolved { case tag(NoteTag), kind(NoteKind) }

    /// "Deixa (segue)" → ("Deixa", false); "Luz geral (para)" → ("Luz geral", true).
    static func stopMark(_ s: String) -> (String, Bool?) {
        let t = s.trimmingCharacters(in: .whitespaces)
        for (mark, v) in [("(para)", true), ("(espera)", true), ("(segue)", false)] where foldName(t).hasSuffix(mark) || t.lowercased().hasSuffix(mark) {
            return (String(t.dropLast(mark.count)).trimmingCharacters(in: .whitespaces), v)
        }
        return (t, nil)
    }

    /// "situação: Nome = tipo" → (nome, tipo); nil se a linha não é uma definição.
    private static func definition(_ line: String) -> (String, String)? {
        let low = line.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
        guard low.hasPrefix("situacao:"), let colon = line.firstIndex(of: ":") else { return nil }
        let rest = String(line[line.index(after: colon)...])
        if let eq = rest.lastIndex(of: "=") {
            return (String(rest[..<eq]).trimmingCharacters(in: .whitespaces), String(rest[rest.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        }
        return (rest.trimmingCharacters(in: .whitespaces), "")
    }

    private static let edge = CharacterSet(charactersIn: " \r")
    private static let separators: Set<String> = ["—", "–", "-", ":"]

    /// Lê o texto. `tags`: as situações que já existem (prontas e do espetáculo).
    public static func parse(_ text: String, tags: [NoteTag] = NoteTag.catalog) -> ParseResult {
        var out = ParseResult()
        var known = tags
        let raw = text.components(separatedBy: .newlines)
        // 1ª passada: situações definidas no próprio texto.
        var defs = Set<Int>()
        for (i, r) in raw.enumerated() {
            guard let (name, kindRaw) = definition(r.trimmingCharacters(in: edge)) else { continue }
            defs.insert(i)
            let (kindText, stops) = stopMark(kindRaw)
            guard let kind = kindText.isEmpty ? .geral : NoteKind.parse(kindText) else {
                out.errors.append("linha \(i + 1): tipo “\(kindText)” não reconhecido")
                continue
            }
            if NoteTag.matchName(name, in: known) != nil { continue } // já existe: usa a que há
            guard !foldName(name).isEmpty, NoteKind.parse(name) == nil else {
                out.errors.append("linha \(i + 1): “\(name)” não serve de nome de situação")
                continue
            }
            let t = NoteTag(name: name, kind: kind, stops: stops == true ? true : nil)
            known.append(t)
            out.newTags.append(t)
        }
        for (i, r) in raw.enumerated() where !defs.contains(i) {
            let line = r.trimmingCharacters(in: edge)
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("#") { continue }
            var timeCol = "", songCol = "", textCol = ""
            var resolved: Resolved?
            var stop: Bool?
            if line.contains("\t") {
                let cols = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
                // 4 colunas: tempo, música, situação, texto. 3: tempo, situação, texto. 2: tempo, texto.
                timeCol = cols[0]
                var typeCol = ""
                switch cols.count {
                case 1: break
                case 2: textCol = cols[1]
                case 3: typeCol = cols[1]; textCol = cols[2]
                default: songCol = cols[1]; typeCol = cols[2]; textCol = cols[3...].joined(separator: " ")
                }
                (typeCol, stop) = stopMark(typeCol)
                if !typeCol.isEmpty {
                    if let t = NoteTag.match(typeCol, in: known) { resolved = .tag(t) }
                    else if let k = NoteKind.parse(typeCol) { resolved = .kind(k) }
                    else { textCol = typeCol + (textCol.isEmpty ? "" : " — " + textCol) }
                }
            } else {
                // Sem tabulação: tempo, a situação (o trecho mais longo que bater) e o resto é o texto.
                // Outros jeitos de dizer ("segue", "blackout") só valem seguidos de ":" ou "—" ou no fim
                // da linha, para um texto livre como "Entrada da Clara" não virar situação.
                let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                timeCol = words.first ?? ""
                let rest = Array(words.dropFirst())
                var used = 0
                for k in stride(from: min(6, rest.count), through: 1, by: -1) {
                    let cand = rest[0..<k].joined(separator: " ")
                    let sepAfter = cand.hasSuffix(":") || k == rest.count || separators.contains(rest[k])
                    if let t = NoteTag.matchName(cand, in: known) { resolved = .tag(t); used = k; break }
                    if sepAfter, let t = NoteTag.match(cand, in: known) { resolved = .tag(t); used = k; break }
                    if let kd = NoteKind.parse(cand) { resolved = .kind(kd); used = k; break }
                }
                var tail = Array(rest.dropFirst(used))
                if used > 0, let w = tail.first, case let (empty, v?) = stopMark(w), empty.isEmpty {
                    stop = v
                    tail.removeFirst()
                }
                textCol = tail.joined(separator: " ")
            }
            textCol = textCol.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "—–-:")))
            var l = Line(seconds: nil, songNumber: nil, songOffset: nil, kind: .geral, tag: nil, text: textCol)
            l.stop = stop
            switch resolved {
            case .tag(let t): l.tag = t.id; l.kind = t.kind
            case .kind(let k): l.kind = k
            case nil: break
            }
            if let (n, off) = parseSongRef(songCol) ?? parseSongRef(timeCol) {
                l.songNumber = n
                l.songOffset = off
            }
            if let s = parseTime(timeCol), s >= 0 { l.seconds = s }
            if l.seconds == nil && l.songNumber == nil {
                out.errors.append("linha \(i + 1): tempo não reconhecido (“\(timeCol)”)")
                continue
            }
            if l.text.isEmpty && l.tag == nil && l.kind == .geral {
                out.errors.append("linha \(i + 1): falta o texto")
                continue
            }
            out.lines.append(l)
        }
        return out
    }

    /// Converte as linhas em anotações do projeto. Referência a música inexistente vira erro.
    public static func notes(from lines: [Line], in p: Project) -> (notes: [ShowNote], errors: [String]) {
        var notes: [ShowNote] = []
        var errors: [String] = []
        for l in lines {
            var base = ShowNote(text: l.text, kind: l.kind, tag: l.tag)
            if let s = l.stop {
                base.stop = s
                if p.defaultStops(base) == s { base.stop = nil }
            }
            if let n = l.songNumber, let off = l.songOffset {
                guard n <= p.songs.count else {
                    let what = l.text.isEmpty ? (l.tag ?? "") : l.text
                    errors.append("“\(what)”: não existe a música \(n) (o projeto tem \(p.songs.count))")
                    continue
                }
                var note = base
                note.songID = p.songs[n - 1].id
                note.offset = p.samples(off)
                notes.append(note)
            } else if let s = l.seconds {
                notes.append(p.placed(base, at: p.samples(s)))
            }
        }
        return (notes, errors)
    }

    public static func export(_ p: Project) -> String {
        var out = "# Roteiro — \(p.name)\n"
        out += "# tempo\tmúsica (nº + tempo dentro dela; vazio = fixo no tempo)\tsituação ou tipo\ttexto\n"
        if !p.noteTagList.isEmpty {
            out += "# situações deste espetáculo (nome = tipo)\n"
            for t in p.noteTagList { out += "situação: \(t.name) = \(t.kind.label)\(t.stops == true ? " (para)" : "")\n" }
        }
        for (n, t) in p.timedNotes() {
            var ref = ""
            if let s = n.songID, let i = p.songIndex(s) {
                let off = p.seconds(n.offset)
                ref = "\(i + 1)\(off < 0 ? "-" : "+")\(Timecode.format(abs(off)))"
            }
            let text = n.text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            var type = p.noteTag(n.tag)?.name ?? n.kind.label
            if let s = n.stop { type += s ? " (para)" : " (segue)" }
            out += "\(Timecode.format(p.seconds(t)))\t\(ref)\t\(type)\t\(text)\n"
        }
        return out
    }
}
