import Foundation

/// Tempo na timeline, em amostras na taxa da timeline (`Project.sampleRate`).
public typealias SampleTime = Int64

/// Formato do projeto do player. Os tempos são inteiros em amostras para que
/// conversões e arredondamentos sejam determinísticos.
public struct Project: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int = Project.currentFormatVersion
    public var id: UUID = UUID()
    public var name: String
    /// Taxa da timeline (amostras por segundo). Sessão importada: a da sessão.
    public var sampleRate: Double
    public var mode: LayoutMode
    public var tracks: [Track]
    public var media: [Media]
    public var clips: [Clip]
    /// Músicas. No modo sequência, a ordem deste array é a ordem do espetáculo.
    public var songs: [Song]
    /// Ligações entre músicas consecutivas (só no modo sequência), chave = música de origem.
    public var links: [Link]
    public var masterGainDB: Double = 0
    /// Sessão do Audition de origem, quando importada.
    public var origin: SessionOrigin?
    /// Revisão do projeto, incrementada a cada gravação.
    public var revision: Int = 0
    /// Roteiro: anotações no tempo (luz, cortina…). Opcional para projetos antigos abrirem; use `noteList`.
    public var notes: [ShowNote]?
    /// Situações criadas neste espetáculo (as prontas vêm do app). Opcional; use `noteTagList`.
    public var noteTags: [NoteTag]?

    public init(name: String, sampleRate: Double, mode: LayoutMode) {
        self.name = name
        self.sampleRate = sampleRate
        self.mode = mode
        self.tracks = []
        self.media = []
        self.clips = []
        self.songs = []
        self.links = []
    }

    public enum LayoutMode: String, Codable, Sendable {
        /// Sequência simples montada no player: posições calculadas pelas ligações.
        case sequence
        /// Sessão importada do Audition: posições preservadas como na origem.
        case imported
    }

    // MARK: Consultas

    public func media(_ id: UUID) -> Media? { media.first { $0.id == id } }
    public func clip(_ id: UUID) -> Clip? { clips.first { $0.id == id } }
    public func track(_ id: UUID) -> Track? { tracks.first { $0.id == id } }
    public func song(_ id: UUID) -> Song? { songs.first { $0.id == id } }
    public func clipIndex(_ id: UUID) -> Int? { clips.firstIndex { $0.id == id } }
    public func songIndex(_ id: UUID) -> Int? { songs.firstIndex { $0.id == id } }

    public func song(containing clipID: UUID) -> Song? {
        songs.first { $0.clipIDs.contains(clipID) }
    }

    /// Fim do último clipe: duração total do espetáculo.
    public var duration: SampleTime {
        clips.map { $0.end }.max() ?? 0
    }

    public func link(from songID: UUID) -> Link? { links.first { $0.fromSongID == songID } }

    public func seconds(_ t: SampleTime) -> Double { Double(t) / sampleRate }
    public func samples(_ seconds: Double) -> SampleTime { SampleTime((seconds * sampleRate).rounded()) }
}

public struct Track: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var gainDB: Double = 0
    public var muted: Bool = false
    public var solo: Bool = false
    /// Identificador da trilha na sessão de origem.
    public var originID: String?

    public init(name: String, originID: String? = nil) {
        self.name = name
        self.originID = originID
    }
}

public struct Media: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    /// Caminho absoluto resolvido no Mac.
    public var path: String
    /// Caminho como registrado na sessão de origem (pode ser de outro computador).
    public var originalPath: String?
    public var originRelativePath: String?
    public var originFileID: String?
    public var sampleRate: Double
    public var channels: Int
    /// Duração em quadros na taxa da própria mídia.
    public var frames: Int64
    public var fileSize: Int64
    public var modified: Date?

    public init(path: String, sampleRate: Double, channels: Int, frames: Int64, fileSize: Int64, modified: Date?) {
        self.path = path
        self.sampleRate = sampleRate
        self.channels = channels
        self.frames = frames
        self.fileSize = fileSize
        self.modified = modified
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var fileName: String { (path as NSString).lastPathComponent }
}

public enum FadeCurve: String, Codable, CaseIterable, Sendable {
    case linear, equalPower, log, sCurve

    public var label: String {
        switch self {
        case .linear: return "Linear"
        case .equalPower: return "Potência constante"
        case .log: return "Logarítmica"
        case .sCurve: return "Curva S"
        }
    }
}

public struct Fade: Codable, Equatable, Sendable {
    /// Duração em amostras da timeline. Zero = sem fade.
    public var length: SampleTime
    public var curve: FadeCurve

    public init(length: SampleTime = 0, curve: FadeCurve = .linear) {
        self.length = length
        self.curve = curve
    }

    public static let none = Fade()
}

/// Ponto de automação de volume. `time` é relativo ao início do clipe.
public struct GainPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var time: SampleTime
    public var db: Double

    public init(time: SampleTime, db: Double) {
        self.time = time
        self.db = db
    }
}

public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var trackID: UUID
    public var mediaID: UUID
    /// Início na timeline.
    public var start: SampleTime
    /// Duração na timeline.
    public var length: SampleTime
    /// Ponto de entrada na mídia, em quadros na taxa da mídia.
    public var sourceIn: Int64
    public var color: ClipColor
    /// Ganho base do clipe inteiro.
    public var gainDB: Double = 0
    /// Envelope (variação no tempo), pontos em ordem de tempo.
    public var envelope: [GainPoint] = []
    public var fadeIn: Fade = .none
    public var fadeOut: Fade = .none
    public var muted: Bool = false
    /// Valores vindos da sessão de origem, para rastreabilidade e atualização.
    public var origin: ClipOrigin?
    /// Propriedades ajustadas no player que substituem a origem
    /// ("gain", "envelope", "fadeIn", "fadeOut", "color", "name").
    public var overrides: Set<String> = []

    public init(name: String, trackID: UUID, mediaID: UUID, start: SampleTime, length: SampleTime, sourceIn: Int64, color: ClipColor) {
        self.name = name
        self.trackID = trackID
        self.mediaID = mediaID
        self.start = start
        self.length = length
        self.sourceIn = sourceIn
        self.color = color
    }

    public var end: SampleTime { start + length }

    public func sortedEnvelope() -> [GainPoint] { envelope.sorted { $0.time < $1.time } }
}

public struct ClipOrigin: Codable, Equatable, Sendable {
    public var sessionClipID: String
    public var sessionTrackID: String
    public var fileID: String
    public var name: String
    public var start: SampleTime
    public var length: SampleTime
    public var sourceIn: Int64
    public var gainDB: Double
    public var envelope: [GainPoint]
    public var fadeIn: Fade
    public var fadeOut: Fade
    public var hue: Double?
}

public struct Song: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var color: ClipColor
    /// Clipes que compõem a música, associados explicitamente.
    public var clipIDs: [UUID]
    /// Entrou pela fila durante a execução ("Tocar a seguir"): referência a uma música do
    /// espetáculo encaixada depois da que tocava. Nil nas músicas da ordem desenhada.
    public var queuedAt: Date?
    /// Sessão importada: quanto as músicas seguintes andaram para frente quando esta entrou
    /// pela fila (para tirá-la e voltar tudo ao lugar).
    public var queueShift: SampleTime?

    public init(name: String, color: ClipColor, clipIDs: [UUID]) {
        self.name = name
        self.color = color
        self.clipIDs = clipIDs
    }
}

public enum TransitionKind: String, Codable, CaseIterable, Sendable {
    case cut, crossfade, pause

    public var label: String {
        switch self {
        case .cut: return "Corte seco"
        case .crossfade: return "Crossfade"
        case .pause: return "Pausa temporizada"
        }
    }
}

/// Ligação entre uma música e a seguinte na sequência.
public struct Link: Codable, Equatable, Sendable {
    public var fromSongID: UUID
    public var kind: TransitionKind
    /// Duração em segundos (crossfade: sobreposição; pausa: silêncio). Ignorada no corte.
    public var duration: Double

    public init(fromSongID: UUID, kind: TransitionKind = .cut, duration: Double = 0) {
        self.fromSongID = fromSongID
        self.kind = kind
        self.duration = duration
    }
}

public struct SessionOrigin: Codable, Equatable, Sendable {
    public var path: String
    public var importedAt: Date
    public var fileModified: Date?
    public var fileSize: Int64
    public var sessionSampleRate: Double
    public var appVersion: String?
    public var report: CompatibilityReport
}

/// Cores nomeadas para os clipes. A cor sempre aparece acompanhada do nome.
public enum ClipColor: Int, Codable, CaseIterable, Sendable {
    case vermelho, laranja, ambar, verde, turquesa, azul, violeta, rosa, cinza

    public var name: String {
        switch self {
        case .vermelho: return "Vermelho"
        case .laranja: return "Laranja"
        case .ambar: return "Âmbar"
        case .verde: return "Verde"
        case .turquesa: return "Turquesa"
        case .azul: return "Azul"
        case .violeta: return "Violeta"
        case .rosa: return "Rosa"
        case .cinza: return "Cinza"
        }
    }

    /// Matiz aproximado em graus (0–360).
    public var hue: Double {
        switch self {
        case .vermelho: return 2
        case .laranja: return 28
        case .ambar: return 45
        case .verde: return 130
        case .turquesa: return 175
        case .azul: return 215
        case .violeta: return 268
        case .rosa: return 325
        case .cinza: return -1
        }
    }

    /// Cor mais próxima de um matiz do Audition (-1 = sem cor).
    public static func nearest(hue: Double?) -> ClipColor? {
        guard let hue, hue >= 0 else { return nil }
        let candidates = ClipColor.allCases.filter { $0 != .cinza }
        func distance(_ c: ClipColor) -> Double {
            let d = abs(c.hue - hue).truncatingRemainder(dividingBy: 360)
            return min(d, 360 - d)
        }
        return candidates.min { distance($0) < distance($1) }
    }

    public static func cycling(_ index: Int) -> ClipColor {
        let palette: [ClipColor] = [.azul, .laranja, .verde, .violeta, .ambar, .turquesa, .rosa, .vermelho]
        return palette[((index % palette.count) + palette.count) % palette.count]
    }
}
