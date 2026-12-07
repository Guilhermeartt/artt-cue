import Foundation

/// Lista de projetos recentes (caminhos dos arquivos), do mais novo para o mais antigo.
/// O app guarda a lista nas preferências e monta Arquivo › Abrir recente com ela.
public enum RecentProjects {
    public static let limit = 10

    /// Põe `path` no topo, sem repetir o mesmo arquivo, e corta no limite.
    public static func adding(_ path: String, to list: [String], limit: Int = limit) -> [String] {
        let key = standard(path)
        var out = [path]
        for p in list where standard(p) != key { out.append(p) }
        return Array(out.prefix(max(limit, 1)))
    }

    public static func removing(_ path: String, from list: [String]) -> [String] {
        let key = standard(path)
        return list.filter { standard($0) != key }
    }

    /// Nomes para o menu: o do arquivo sem a extensão; quando dois projetos têm o mesmo
    /// nome, acrescenta as pastas que bastam para distingui-los ("Ensaio — 2025/audio").
    public static func titles(_ list: [String]) -> [String] {
        let urls = list.map { URL(fileURLWithPath: $0) }
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        let folders = urls.map { Array($0.deletingLastPathComponent().pathComponents.dropFirst()) }
        return list.indices.map { i in
            let twins = list.indices.filter { $0 != i && names[$0] == names[i] }
            guard !twins.isEmpty else { return names[i] }
            var depth = 1
            while depth < folders[i].count,
                  twins.contains(where: { folders[$0].suffix(depth) == folders[i].suffix(depth) }) {
                depth += 1
            }
            let tail = folders[i].suffix(depth).joined(separator: "/")
            return tail.isEmpty ? names[i] : "\(names[i]) — \(tail)"
        }
    }

    static func standard(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
}
