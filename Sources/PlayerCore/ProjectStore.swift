import Foundation

public enum ProjectStoreError: LocalizedError {
    case newerFormat(Int)

    public var errorDescription: String? {
        switch self {
        case .newerFormat(let v): return "O projeto usa o formato \(v), mais novo que este aplicativo (\(Project.currentFormatVersion))."
        }
    }
}

/// Gravação do projeto em JSON, atômica, com cópia da revisão anterior.
public enum ProjectStore {
    public static let fileExtension = "espetaculo"

    public static func encode(_ project: Project) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(project)
    }

    public static func decode(_ data: Data) throws -> Project {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        struct Header: Decodable { var formatVersion: Int }
        let h = try dec.decode(Header.self, from: data)
        if h.formatVersion > Project.currentFormatVersion { throw ProjectStoreError.newerFormat(h.formatVersion) }
        return try dec.decode(Project.self, from: data)
    }

    public static func load(_ url: URL) throws -> Project {
        try decode(Data(contentsOf: url))
    }

    /// Grava em arquivo temporário na mesma pasta e troca de uma vez.
    /// A versão anterior fica em `<nome>.anterior.espetaculo`.
    @discardableResult
    public static func save(_ project: Project, to url: URL) throws -> Project {
        var p = project
        p.revision += 1
        let data = try encode(p)
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .atomic)
        if fm.fileExists(atPath: url.path) {
            let backup = backupURL(for: url)
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: url, to: backup)
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
        return p
    }

    public static func backupURL(for url: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent("\(base).anterior.\(fileExtension)")
    }
}

/// Projeto levado para outro computador: as mídias que não estão no caminho gravado são
/// procuradas pelo nome na pasta do projeto e nas subpastas (até 4 níveis), como numa
/// pasta "Músicas" ao lado do `.espetaculo`. Com tamanho gravado, só aceita o mesmo tamanho.
public enum MediaRelocator {
    public static func relocateMissing(_ project: Project, near projectURL: URL) -> (project: Project, found: Int) {
        let fm = FileManager.default
        let missing = project.media.indices.filter { !fm.fileExists(atPath: project.media[$0].path) }
        guard !missing.isEmpty else { return (project, 0) }
        let base = projectURL.deletingLastPathComponent()
        var byName: [String: [URL]] = [:]
        if let en = fm.enumerator(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let u as URL in en {
                if en.level > 4 { en.skipDescendants(); continue }
                byName[u.lastPathComponent.precomposedStringWithCanonicalMapping, default: []].append(u)
            }
        }
        var p = project, found = 0
        for i in missing {
            let m = p.media[i]
            let candidates = byName[m.fileName.precomposedStringWithCanonicalMapping] ?? []
            let match = candidates.first { m.fileSize <= 0 || MediaLocator.fileAttributes($0).size == m.fileSize }
            guard let url = match else { continue }
            p.media[i].path = url.path
            found += 1
        }
        return (p, found)
    }
}

/// Verificação das mídias de um projeto.
public enum MediaCheck {
    public struct Issue: Identifiable {
        public var id: UUID { mediaID }
        public let mediaID: UUID
        public let text: String
    }

    public static func verify(_ project: Project, probe: (URL) -> MediaInfo?) -> [Issue] {
        var issues: [Issue] = []
        for m in project.media {
            let used = project.clips.contains { $0.mediaID == m.id }
            guard used else { continue }
            guard FileManager.default.fileExists(atPath: m.path) else {
                issues.append(Issue(mediaID: m.id, text: "Arquivo não encontrado: \(m.fileName)"))
                continue
            }
            guard let info = probe(m.url) else {
                issues.append(Issue(mediaID: m.id, text: "Arquivo ilegível: \(m.fileName)"))
                continue
            }
            if m.frames > 0 && (info.frames != m.frames || info.channels != m.channels || info.sampleRate != m.sampleRate) {
                issues.append(Issue(mediaID: m.id, text: "Arquivo diferente do registrado (duração, canais ou taxa): \(m.fileName)"))
            }
        }
        return issues
    }
}
