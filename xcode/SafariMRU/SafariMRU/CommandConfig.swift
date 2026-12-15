import Foundation
import os.log

/// Configuração do ⌘T em ~/Library/Application Support/SafariMRU/commands.json.
/// Relida a cada abertura da barra, então editar o arquivo vale sem reiniciar o app.
enum CommandConfig {
    private static let log = Logger(subsystem: "SafariMRU", category: "commands")

    private struct File: Decodable {
        var modes: [String: CommandMode]?
    }

    private static let example = """
    {
      "modes": {
        "gh": { "label": "GitHub", "url": "https://github.com/search?type=repositories&q=%s" }
      }
    }

    """

    static var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "SafariMRU", directoryHint: .isDirectory)
            .appending(path: "commands.json", directoryHint: .notDirectory)
    }

    /// Cria o arquivo com o exemplo se ainda não existir.
    static func ensureFile() {
        let url = fileURL
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(example.utf8).write(to: url)
        } catch {
            log.error("não criou \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Modos com prefixo, com as chaves em minúsculas. Arquivo inválido → sem modos.
    static func loadModes() -> [String: CommandMode] {
        ensureFile()
        do {
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: fileURL))
            var modes: [String: CommandMode] = [:]
            for (key, mode) in file.modes ?? [:] {
                let k = key.trimmingCharacters(in: .whitespaces).lowercased()
                if !k.isEmpty, !k.contains(where: \.isWhitespace) { modes[k] = mode }
            }
            return modes
        } catch {
            log.error("commands.json inválido: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }
}
