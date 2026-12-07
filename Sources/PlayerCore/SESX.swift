import Foundation

// MARK: - Estrutura lida do arquivo

public struct SESXSession {
    public var sampleRate: Double = 48000
    public var duration: Int64 = 0
    public var appVersion: String?
    public var files: [SESXFile] = []
    public var tracks: [SESXTrack] = []
}

public struct SESXFile {
    public var id: String
    public var absolutePath: String?
    public var relativePath: String?
}

public struct SESXFade {
    public var startPoint: Int64 = 0
    public var endPoint: Int64 = 0
    public var type: String?
    public var shape: String?
    public var length: Int64 { max(0, endPoint - startPoint) }
}

public struct SESXClip {
    public var id: String
    public var name: String
    public var fileID: String
    public var startPoint: Int64
    public var endPoint: Int64
    public var sourceIn: Int64
    public var sourceOut: Int64
    public var hue: Double?
    public var offline: Bool
    public var volume: Double = 1
    public var staticGain: Double = 1
    public var keyframes: [(offset: Int64, value: Double)] = []
    public var mute = false
    public var pan: Double = 0
    public var fadeIn = SESXFade()
    public var fadeOut = SESXFade()
    public var stretchRatio: Double = 1
    public var effects: [String] = []
    public var essentialSound = false
}

public struct SESXTrack {
    public enum Kind: String { case audio, master, bus, video, other }
    public var id: String
    public var kind: Kind
    public var name: String = ""
    public var hue: Double?
    public var volume: Double = 1
    public var staticGain: Double = 1
    public var mute = false
    public var solo = false
    public var pan: Double = 0
    public var volumeAutomated = false
    public var effects: [String] = []
    public var clips: [SESXClip] = []
}

public enum SESXError: LocalizedError {
    case unreadable(String)
    case notSESX

    public var errorDescription: String? {
        switch self {
        case .unreadable(let m): return "Não foi possível ler a sessão: \(m)"
        case .notSESX: return "O arquivo não parece ser uma sessão multitrack do Audition (.sesx)."
        }
    }
}

// MARK: - Leitura do XML

public final class SESXParser: NSObject, XMLParserDelegate {
    private var session = SESXSession()
    private var stack: [String] = []
    private var track: SESXTrack?
    private var clip: SESXClip?
    private var componentID: String?
    private var componentPowered = true
    private var componentLabel = ""
    private var parameterName: String?
    private var parameterIndex: String?
    private var text = ""
    private var sawSesx = false

    private static let knownComponents: Set<String> = [
        "trackFader", "trackMute", "trackPan", "trackEQ", "clipGain", "clipMute", "clipPan",
    ]

    public static func parse(url: URL) throws -> SESXSession {
        guard let data = try? Data(contentsOf: url) else { throw SESXError.unreadable(url.path) }
        return try parse(data: data)
    }

    public static func parse(data: Data) throws -> SESXSession {
        let p = SESXParser()
        let xml = XMLParser(data: data)
        xml.delegate = p
        if !xml.parse() {
            throw SESXError.unreadable(xml.parserError?.localizedDescription ?? "XML inválido")
        }
        guard p.sawSesx else { throw SESXError.notSESX }
        return p.session
    }

    private func i64(_ s: String?) -> Int64 { Int64(s ?? "") ?? Int64(Double(s ?? "") ?? 0) }
    private func dbl(_ s: String?) -> Double? { s.flatMap(Double.init) }

    public func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                       qualifiedName: String?, attributes a: [String: String] = [:]) {
        let parent = stack.last
        stack.append(name)
        text = ""
        switch name {
        case "sesx":
            sawSesx = true
        case "session":
            session.sampleRate = dbl(a["sampleRate"]) ?? 48000
            session.duration = i64(a["duration"])
            session.appVersion = a["appVersion"]
        case "file" where parent == "files":
            session.files.append(SESXFile(id: a["id"] ?? "", absolutePath: a["absolutePath"], relativePath: a["relativePath"]))
        case "audioTrack", "masterTrack", "busTrack", "videoTrack":
            let kind: SESXTrack.Kind = name == "audioTrack" ? .audio : name == "masterTrack" ? .master : name == "busTrack" ? .bus : .video
            track = SESXTrack(id: a["id"] ?? UUID().uuidString, kind: kind)
        case "trackParameters":
            if let h = dbl(a["trackHue"]) { track?.hue = h }
        case "trackAudioParameters":
            track?.solo = a["solo"] == "true"
        case "audioClip":
            clip = SESXClip(id: a["id"] ?? "", name: a["name"] ?? "", fileID: a["fileID"] ?? "",
                            startPoint: i64(a["startPoint"]), endPoint: i64(a["endPoint"]),
                            sourceIn: i64(a["sourceInPoint"]), sourceOut: i64(a["sourceOutPoint"]),
                            hue: dbl(a["hue"]), offline: a["offline"] == "true")
        case "properties" where clip != nil:
            if (a["properties"] ?? "").contains("BasicAdjustmentsProperty") { clip?.essentialSound = true }
        case "component":
            componentID = a["id"]
            componentPowered = a["powered"] != "false"
            componentLabel = a["name"] ?? a["componentID"] ?? "efeito"
            if let cid = componentID, !SESXParser.knownComponents.contains(cid) || (cid == "trackEQ" && componentPowered) {
                if componentPowered {
                    if clip != nil { clip?.effects.append(componentLabel) } else { track?.effects.append(componentLabel) }
                }
            } else if componentID == nil, componentPowered {
                if clip != nil { clip?.effects.append(componentLabel) } else { track?.effects.append(componentLabel) }
            }
        case "parameter" where parent == "component":
            parameterName = a["name"]
            parameterIndex = a["index"]
            let v = dbl(a["parameterValue"]) ?? 0
            apply(parameter: parameterName, index: parameterIndex, value: v)
        case "parameterKeyframe":
            let off = i64(a["sampleOffset"])
            let v = dbl(a["value"]) ?? 0
            if componentID == "clipGain", parameterName == "volume" {
                clip?.keyframes.append((off, v))
            } else if componentID == "trackFader", parameterName == "volume" {
                track?.volumeAutomated = true
            }
        case "fadeIn" where clip != nil:
            clip?.fadeIn = SESXFade(startPoint: i64(a["startPoint"]), endPoint: i64(a["endPoint"]), type: a["type"], shape: a["shape"])
        case "fadeOut" where clip != nil:
            clip?.fadeOut = SESXFade(startPoint: i64(a["startPoint"]), endPoint: i64(a["endPoint"]), type: a["type"], shape: a["shape"])
        case "clipStretch" where clip != nil:
            clip?.stretchRatio = dbl(a["stretchRatio"]) ?? 1
        default:
            break
        }
    }

    private func apply(parameter: String?, index: String?, value: Double) {
        switch componentID {
        case "clipGain":
            if parameter == "volume" { clip?.volume = value }
            if parameter == "static gain" { clip?.staticGain = value }
        case "clipMute":
            if parameter == "mute" { clip?.mute = value != 0 }
        case "clipPan":
            if index == "0" { clip?.pan = value }
        case "trackFader":
            if parameter == "volume" { track?.volume = value }
            if parameter == "static gain" { track?.staticGain = value }
        case "trackMute":
            if parameter == "mute" { track?.mute = value != 0 }
        case "trackPan":
            if index == "0" { track?.pan = value }
        default:
            break
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    public func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        stack.removeLast()
        switch name {
        case "name" where stack.last == "trackParameters":
            track?.name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "audioClip":
            if let c = clip { track?.clips.append(c) }
            clip = nil
        case "audioTrack", "masterTrack", "busTrack", "videoTrack":
            if let t = track { session.tracks.append(t) }
            track = nil
        case "component":
            componentID = nil
        case "parameter":
            parameterName = nil
            parameterIndex = nil
        default:
            break
        }
    }
}

// MARK: - Relatório de compatibilidade

public struct CompatibilityReport: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Lido e reproduzido como no Audition.
        case faithful
        /// Lido com transformação documentada.
        case transformed
        /// Presente na sessão e não reproduzido pelo player: altera o som.
        case unsupported
        /// Mídia ou dado não encontrado.
        case missing

        public var label: String {
            switch self {
            case .faithful: return "Fiel"
            case .transformed: return "Transformado"
            case .unsupported: return "Sem suporte"
            case .missing: return "Ausente"
            }
        }
    }

    public struct Item: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var feature: String
        public var status: Status
        public var detail: String
    }

    public var items: [Item] = []

    public var blocking: [Item] { items.filter { $0.status == .unsupported || $0.status == .missing } }

    mutating func add(_ feature: String, _ status: Status, _ detail: String) {
        items.append(Item(feature: feature, status: status, detail: detail))
    }
}

// MARK: - Mídia

public struct MediaInfo {
    public var sampleRate: Double
    public var channels: Int
    public var frames: Int64

    public init(sampleRate: Double, channels: Int, frames: Int64) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.frames = frames
    }
}

public enum MediaLocator {
    /// Procura a mídia referenciada: caminho absoluto, relativo à sessão, nome do arquivo
    /// na pasta da sessão e em subpastas próximas.
    public static func resolve(absolutePath: String?, relativePath: String?, near base: URL) -> URL? {
        let fm = FileManager.default
        if let abs = absolutePath, abs.hasPrefix("/"), fm.fileExists(atPath: abs) {
            return URL(fileURLWithPath: abs)
        }
        if let rel = relativePath {
            let u = base.appendingPathComponent(rel.replacingOccurrences(of: "\\", with: "/"))
            if fm.fileExists(atPath: u.path) { return u }
        }
        let name = ((absolutePath ?? relativePath ?? "").replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }
        let direct = base.appendingPathComponent(name)
        if fm.fileExists(atPath: direct.path) { return direct }
        if let en = fm.enumerator(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let u as URL in en {
                if en.level > 4 { en.skipDescendants(); continue }
                if u.lastPathComponent == name { return u }
            }
        }
        return nil
    }

    public static func fileAttributes(_ url: URL) -> (size: Int64, modified: Date?) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attrs?[.size] as? NSNumber)?.int64Value ?? 0, attrs?[.modificationDate] as? Date)
    }
}

// MARK: - Conversão para projeto

public enum SESXImporter {
    public typealias Probe = (URL) -> MediaInfo?

    public static func importSession(url: URL, probe: Probe) throws -> Project {
        let session = try SESXParser.parse(url: url)
        return makeProject(session: session, sessionURL: url, probe: probe)
    }

    static func fadeCurve(_ f: SESXFade) -> FadeCurve {
        switch (f.type ?? "").lowercased() {
        case "log", "logarithmic": return .log
        case "cosine", "scurve", "s-curve": return .sCurve
        default: return .linear
        }
    }

    public static func makeProject(session: SESXSession, sessionURL: URL, probe: Probe) -> Project {
        let rate = session.sampleRate
        var project = Project(name: sessionURL.deletingPathExtension().lastPathComponent, sampleRate: rate, mode: .imported)
        var report = CompatibilityReport()
        let base = sessionURL.deletingLastPathComponent()

        // Mídias
        var mediaByFileID: [String: UUID] = [:]
        var missing: [String] = []
        var rateMismatch = 0, monoCount = 0, multiCount = 0
        for f in session.files {
            let shown = ((f.absolutePath ?? f.relativePath ?? f.id).replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            guard let u = MediaLocator.resolve(absolutePath: f.absolutePath, relativePath: f.relativePath, near: base),
                  let info = probe(u) else {
                missing.append(shown)
                // Mídia ausente fica registrada para relocalização.
                var m = Media(path: f.absolutePath ?? f.relativePath ?? shown, sampleRate: rate, channels: 2, frames: 0, fileSize: 0, modified: nil)
                m.originalPath = f.absolutePath
                m.originRelativePath = f.relativePath
                m.originFileID = f.id
                project.media.append(m)
                mediaByFileID[f.id] = m.id
                continue
            }
            let attrs = MediaLocator.fileAttributes(u)
            var m = Media(path: u.path, sampleRate: info.sampleRate, channels: info.channels, frames: info.frames,
                          fileSize: attrs.size, modified: attrs.modified)
            m.originalPath = f.absolutePath
            m.originRelativePath = f.relativePath
            m.originFileID = f.id
            if info.sampleRate != rate { rateMismatch += 1 }
            if info.channels == 1 { monoCount += 1 }
            if info.channels > 2 { multiCount += 1 }
            project.media.append(m)
            mediaByFileID[f.id] = m.id
        }

        // Trilhas e clipes
        var clipCount = 0, colorCount = 0, keyframeClips = 0, fadeCount = 0
        var stretched: [String] = [], panned: [String] = [], effects: [String] = [], essential: [String] = []
        var offline: [String] = [], beyondMedia: [String] = []
        var otherTracks: [String] = []
        var trackAutomation: [String] = []
        var anyMute = false
        for t in session.tracks {
            switch t.kind {
            case .master:
                project.masterGainDB = Gain.db(t.volume * t.staticGain)
                if !t.effects.isEmpty { effects.append(contentsOf: t.effects.map { "Master: \($0)" }) }
                if t.volumeAutomated { trackAutomation.append("Master") }
                continue
            case .bus, .video, .other:
                otherTracks.append(t.name.isEmpty ? t.kind.rawValue : t.name)
                continue
            case .audio:
                break
            }
            var tr = Track(name: t.name.isEmpty ? "Trilha \(project.tracks.count + 1)" : t.name, originID: t.id)
            tr.gainDB = Gain.db(t.volume * t.staticGain)
            tr.muted = t.mute
            tr.solo = t.solo
            anyMute = anyMute || t.mute || t.solo
            if t.pan != 0 { panned.append("Trilha \(tr.name)") }
            if t.volumeAutomated { trackAutomation.append(tr.name) }
            effects.append(contentsOf: t.effects.map { "\(tr.name): \($0)" })
            project.tracks.append(tr)

            for sc in t.clips {
                guard let mid = mediaByFileID[sc.fileID], let media = project.media(mid) else {
                    missing.append(sc.name)
                    continue
                }
                clipCount += 1
                let length = max(0, sc.endPoint - sc.startPoint)
                let ratio = media.sampleRate / rate
                let sourceInFrames = Int64((Double(sc.sourceIn) * ratio).rounded())
                let hueColor = ClipColor.nearest(hue: sc.hue) ?? ClipColor.nearest(hue: t.hue)
                if hueColor != nil { colorCount += 1 }
                var c = Clip(name: sc.name, trackID: tr.id, mediaID: mid, start: sc.startPoint, length: length,
                             sourceIn: sourceInFrames, color: hueColor ?? ClipColor.cycling(clipCount - 1))
                c.muted = sc.mute
                anyMute = anyMute || sc.mute
                // Ganho: static gain é linear; sem keyframes, o volume também é aplicado como linear.
                var gainLin = sc.staticGain
                if sc.keyframes.isEmpty { gainLin *= sc.volume }
                c.gainDB = Gain.db(gainLin)
                if !sc.keyframes.isEmpty {
                    keyframeClips += 1
                    // sampleOffset está na base da mídia (a partir do início do arquivo, na taxa da sessão).
                    c.envelope = sc.keyframes.map {
                        GainPoint(time: $0.offset - sc.sourceIn, db: Gain.auditionFaderValueToDB($0.value))
                    }.sorted { $0.time < $1.time }
                }
                if sc.fadeIn.length > 0 {
                    c.fadeIn = Fade(length: min(sc.fadeIn.length, length), curve: fadeCurve(sc.fadeIn))
                    fadeCount += 1
                }
                if sc.fadeOut.length > 0 {
                    c.fadeOut = Fade(length: min(sc.fadeOut.length, length), curve: fadeCurve(sc.fadeOut))
                    fadeCount += 1
                }
                if abs(sc.stretchRatio - 1) > 1e-6 { stretched.append(sc.name) }
                if sc.pan != 0 { panned.append(sc.name) }
                if !sc.effects.isEmpty { effects.append(contentsOf: sc.effects.map { "\(sc.name): \($0)" }) }
                if sc.essentialSound { essential.append(sc.name) }
                if sc.offline { offline.append(sc.name) }
                if media.frames > 0 {
                    let needed = sourceInFrames + Int64((Double(length) * ratio).rounded())
                    if needed > media.frames + 2 { beyondMedia.append(sc.name) }
                }
                c.origin = ClipOrigin(sessionClipID: sc.id, sessionTrackID: t.id, fileID: sc.fileID, name: sc.name,
                                      start: c.start, length: c.length, sourceIn: c.sourceIn, gainDB: c.gainDB,
                                      envelope: c.envelope, fadeIn: c.fadeIn, fadeOut: c.fadeOut, hue: sc.hue)
                project.clips.append(c)
            }
        }

        // Matriz
        report.add("Trilhas de áudio", .faithful, "\(project.tracks.count) trilha(s) com nome e ordem.")
        report.add("Clipes: posição, entrada na mídia e duração", .faithful,
                   "\(clipCount) clipe(s), em amostras na taxa da sessão (\(Int(rate)) Hz).")
        report.add("Nomes e identificação", .faithful, "Nome e ID de cada clipe e trilha guardados como origem.")
        report.add("Cores", .transformed,
                   "\(colorCount) clipe(s) com cor no Audition, aproximada à paleta nomeada do player; os demais recebem cor automática.")
        report.add("Ganho de clipe e trilha (estático)", .faithful, "Static gain e volume sem automação convertidos para dB.")
        if keyframeClips > 0 {
            report.add("Automação de volume do clipe", .transformed,
                       "\(keyframeClips) clipe(s). Valores do fader convertidos por aproximação calibrada (≈ 0 dB em 0,74). Conferir medindo antes de usar ao vivo.")
        }
        if fadeCount > 0 {
            report.add("Fades de clipe", .transformed, "\(fadeCount) fade(s). Tipo convertido (log, linear, cosseno); o parâmetro de forma não é lido.")
        }
        if rateMismatch > 0 {
            report.add("Taxa de amostragem", .transformed, "\(rateMismatch) mídia(s) em taxa diferente da sessão, convertidas na leitura.")
        }
        if monoCount > 0 { report.add("Mídias mono", .transformed, "\(monoCount) mídia(s) mono tocadas igualmente nos dois lados.") }
        if multiCount > 0 { report.add("Mídias multicanal", .unsupported, "\(multiCount) mídia(s) com mais de 2 canais: só os dois primeiros tocam.") }
        if anyMute { report.add("Mute e solo", .faithful, "Respeitados na reprodução.") }
        if !panned.isEmpty { report.add("Pan", .unsupported, "Pan diferente do centro em: \(panned.joined(separator: ", ")).") }
        if !trackAutomation.isEmpty {
            report.add("Automação de volume de trilha", .unsupported, "Não lida em: \(trackAutomation.joined(separator: ", ")).")
        }
        if !stretched.isEmpty {
            report.add("Time stretch", .unsupported, "O player toca sem stretch: \(stretched.joined(separator: ", ")). Consolidar no Audition.")
        }
        if !essential.isEmpty {
            report.add("Essential Sound / ajustes básicos", .unsupported, "Presente em: \(essential.joined(separator: ", ")). Consolidar no Audition se alterar o som.")
        }
        if !effects.isEmpty {
            report.add("Efeitos", .unsupported, effects.joined(separator: "; ") + ". Consolidar no Audition.")
        }
        if !otherTracks.isEmpty {
            report.add("Buses e outras trilhas", .unsupported, "Ignoradas: \(otherTracks.joined(separator: ", ")). Roteamento de saída não é reproduzido.")
        }
        if !offline.isEmpty { report.add("Clipes offline no Audition", .missing, offline.joined(separator: ", ")) }
        if !missing.isEmpty { report.add("Mídias não encontradas", .missing, missing.joined(separator: ", ") + ". Relocalizar antes de usar.") }
        if !beyondMedia.isEmpty { report.add("Clipes além do fim da mídia", .missing, beyondMedia.joined(separator: ", ")) }

        let attrs = MediaLocator.fileAttributes(sessionURL)
        project.origin = SessionOrigin(path: sessionURL.path, importedAt: Date(), fileModified: attrs.modified,
                                       fileSize: attrs.size, sessionSampleRate: rate, appVersion: session.appVersion,
                                       report: report)
        return project
    }
}
