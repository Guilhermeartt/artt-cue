import Foundation

/// "Atualizar do Audition": compara a sessão salva com a última base importada,
/// preserva ajustes locais com correspondência confiável e prepara a nova versão
/// inteira antes de substituir a carregada.
public struct SessionUpdatePlan {
    public enum ChangeKind: String { case added, removed, moved, content, sound, media }

    public struct Change: Identifiable {
        public let id = UUID()
        public let kind: ChangeKind
        public let text: String
    }

    public var newProject: Project
    public var changes: [Change]
    /// Ajustes locais que não puderam ser levados (clipe removido ou correspondência ambígua).
    public var conflicts: [String]
    public var keptOverrides: Int

    public var isEmpty: Bool { changes.isEmpty && conflicts.isEmpty }
}

public enum SessionUpdater {
    static func key(_ o: ClipOrigin) -> String { "\(o.sessionTrackID)#\(o.sessionClipID)" }

    public static func prepare(current: Project, imported: Project) -> SessionUpdatePlan {
        var new = imported
        new.id = current.id
        new.name = current.name
        new.revision = current.revision
        var changes: [SessionUpdatePlan.Change] = []
        var conflicts: [String] = []
        var kept = 0
        let rate = new.sampleRate

        func secs(_ t: SampleTime) -> String { Timecode.format(Double(t) / rate) }

        // Índices da versão atual
        var oldByKey: [String: Clip] = [:]
        var oldByFileStart: [String: [Clip]] = [:]
        for c in current.clips {
            guard let o = c.origin else { continue }
            oldByKey[key(o)] = c
            let fk = "\(current.media(c.mediaID)?.fileName ?? "")@\(o.start)"
            oldByFileStart[fk, default: []].append(c)
        }
        var matchedOld: Set<UUID> = []
        var idRemap: [UUID: UUID] = [:]

        for i in new.clips.indices {
            guard let o = new.clips[i].origin else { continue }
            var old = oldByKey[key(o)]
            if old == nil {
                let fk = "\(new.media(new.clips[i].mediaID)?.fileName ?? "")@\(o.start)"
                if let candidates = oldByFileStart[fk], candidates.count == 1 { old = candidates[0] }
            }
            guard let old, !matchedOld.contains(old.id), let oo = old.origin else {
                changes.append(.init(kind: .added, text: "Novo clipe: \(new.clips[i].name) em \(secs(new.clips[i].start))"))
                continue
            }
            matchedOld.insert(old.id)
            idRemap[new.clips[i].id] = old.id
            new.clips[i].id = old.id // identidade estável: músicas e seleção continuam valendo
            let name = new.clips[i].name
            if o.start != oo.start {
                changes.append(.init(kind: .moved, text: "\(name): início \(secs(oo.start)) → \(secs(o.start))"))
            }
            if o.length != oo.length || o.sourceIn != oo.sourceIn {
                changes.append(.init(kind: .content, text: "\(name): trecho da mídia ou duração alterados (\(secs(oo.length)) → \(secs(o.length)))"))
            }
            let oldFile = current.media(old.mediaID)?.fileName
            let newFile = new.media(new.clips[i].mediaID)?.fileName
            if oldFile != newFile {
                changes.append(.init(kind: .media, text: "\(name): mídia \(oldFile ?? "?") → \(newFile ?? "?")"))
            }
            if abs(o.gainDB - oo.gainDB) > 0.01 || o.envelope.map(\.time) != oo.envelope.map(\.time)
                || zip(o.envelope, oo.envelope).contains(where: { abs($0.db - $1.db) > 0.01 })
                || o.fadeIn != oo.fadeIn || o.fadeOut != oo.fadeOut {
                changes.append(.init(kind: .sound, text: "\(name): ganho, automação ou fades alterados no Audition"))
            }
            // Ajustes locais
            new.clips[i].color = old.color
            for prop in old.overrides {
                switch prop {
                case "gain": new.clips[i].gainDB = old.gainDB
                case "envelope":
                    if o.length != oo.length || o.sourceIn != oo.sourceIn {
                        conflicts.append("\(name): envelope local mantido, mas o trecho do clipe mudou no Audition. Revise os pontos.")
                    }
                    new.clips[i].envelope = old.envelope
                case "fadeIn": new.clips[i].fadeIn = old.fadeIn
                case "fadeOut": new.clips[i].fadeOut = old.fadeOut
                case "name": new.clips[i].name = old.name
                default: break
                }
                new.clips[i].overrides.insert(prop)
                kept += 1
            }
        }

        for c in current.clips where c.origin != nil && !matchedOld.contains(c.id) {
            changes.append(.init(kind: .removed, text: "Removido: \(c.name) (estava em \(secs(c.start)))"))
            if !c.overrides.isEmpty {
                conflicts.append("\(c.name): ajustes locais (\(c.overrides.sorted().joined(separator: ", "))) sem clipe correspondente na nova versão.")
            }
        }

        // Músicas: mantém associações dos clipes que continuam.
        let newIDs = Set(new.clips.map(\.id))
        new.songs = current.songs.compactMap { s in
            var s = s
            let before = s.clipIDs.count
            s.clipIDs = s.clipIDs.filter { newIDs.contains($0) }
            if s.clipIDs.isEmpty {
                conflicts.append("Música \(s.name): todos os clipes foram removidos; associação desfeita.")
                return nil
            }
            if s.clipIDs.count != before {
                conflicts.append("Música \(s.name): \(before - s.clipIDs.count) clipe(s) da associação não existem mais.")
            }
            return s
        }
        new.links = current.links.filter { l in new.songs.contains { $0.id == l.fromSongID } }
        // Roteiro: as anotações ficam; as presas a uma música que deixou de existir ficam no tempo que tinham.
        new.notes = current.notes
        new.noteTags = current.noteTags
        new.reanchorNotes(previous: current)

        // Faixas: preserva mute/solo/ganho ajustados no player? Não há ajustes de trilha no player nesta versão.
        // Mídias novas ou alteradas
        for m in new.media {
            if let old = current.media.first(where: { $0.originFileID == m.originFileID && $0.originFileID != nil }),
               old.fileSize != m.fileSize || old.modified != m.modified || old.frames != m.frames {
                changes.append(.init(kind: .media, text: "Arquivo alterado em disco: \(m.fileName)"))
            }
        }
        return SessionUpdatePlan(newProject: new, changes: changes, conflicts: conflicts, keptOverrides: kept)
    }
}

public enum Timecode {
    /// mm:ss.cc ou h:mm:ss.cc
    public static func format(_ seconds: Double, centis: Bool = true) -> String {
        let neg = seconds < 0
        let s = abs(seconds)
        let total = Int(s)
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        let cs = Int(((s - Double(total)) * 100).rounded(.down))
        var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
        if centis { out += String(format: ".%02d", cs) }
        return (neg ? "−" : "") + out
    }
}
