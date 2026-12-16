import Foundation
import SQLite3
import os.log

/// Uma página do histórico do Safari.
nonisolated struct HistoryEntry: Equatable, Sendable {
    let url: String
    let title: String
    let visitCount: Int
}

/// Leitura (só leitura) do ~/Library/Safari/History.db, para o ⌘T sugerir sites já visitados.
/// O Safari não expõe o histórico para extensões, então o app lê o banco direto.
/// Precisa de Acesso Total ao Disco; sem ele, as buscas voltam vazias.
nonisolated final class SafariHistory: @unchecked Sendable {
    private static let log = Logger(subsystem: "SafariMRU", category: "history")
    /// Candidatos lidos do banco antes do ranking.
    private static let fetchLimit = 60

    private let queue = DispatchQueue(label: "SafariMRU.history")
    /// Só acessado na `queue`.
    private var db: OpaquePointer?
    private var lastStatus: Status = .unknown

    enum Status: Sendable { case unknown, ok, denied, missing }

    static let defaultFileURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Safari/History.db")

    private let fileURL: URL

    init(fileURL: URL = SafariHistory.defaultFileURL) {
        self.fileURL = fileURL
    }

    /// Último estado conhecido (para o menu). `check()` atualiza.
    var status: Status { queue.sync { lastStatus } }

    /// Tenta abrir o banco e devolve o estado.
    @discardableResult
    func check() -> Status {
        queue.sync { _ = openIfNeeded(); return lastStatus }
    }

    /// Páginas que contêm todas as palavras na URL ou no título, das mais relevantes para as menos.
    func search(_ query: String, limit: Int) async -> [HistoryEntry] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async {
                let rows = self.fetch(tokens)
                continuation.resume(returning: Self.rank(rows, tokens: tokens, limit: limit))
            }
        }
    }

    // MARK: - SQLite (na queue)

    private func openIfNeeded() -> OpaquePointer? {
        if let db { return db }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lastStatus = .missing
            return nil
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(fileURL.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        // Sem Acesso Total ao Disco o open às vezes passa e o erro só aparece na primeira leitura.
        if rc == SQLITE_OK, sqlite3_exec(handle, "SELECT 1 FROM history_items LIMIT 1", nil, nil, nil) == SQLITE_OK {
            sqlite3_busy_timeout(handle, 200)
            db = handle
            lastStatus = .ok
            return handle
        }
        Self.log.info("History.db indisponível: \(String(cString: sqlite3_errmsg(handle)), privacy: .public)")
        sqlite3_close(handle)
        lastStatus = .denied
        return nil
    }

    private func fetch(_ tokens: [String]) -> [HistoryEntry] {
        guard let db = openIfNeeded() else { return [] }

        // Cada palavra precisa aparecer na URL ou no título de alguma visita.
        let match = """
            (i.url LIKE ? ESCAPE '\\' OR EXISTS (
                SELECT 1 FROM history_visits m WHERE m.history_item = i.id AND m.title LIKE ? ESCAPE '\\'))
            """
        let sql = """
            SELECT i.url,
                   COALESCE((SELECT v.title FROM history_visits v
                             WHERE v.history_item = i.id AND v.title IS NOT NULL AND v.title != ''
                             ORDER BY v.visit_time DESC LIMIT 1), ''),
                   i.visit_count
            FROM history_items i
            WHERE i.url LIKE 'http%' AND \(Array(repeating: match, count: tokens.count).joined(separator: " AND "))
            ORDER BY i.visit_count DESC
            LIMIT \(Self.fetchLimit)
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Self.log.error("prepare falhou: \(String(cString: sqlite3_errmsg(db)), privacy: .public)")
            // Conexão pode ter ficado inválida (permissão revogada, banco trocado): reabre na próxima.
            sqlite3_close(db)
            self.db = nil
            return []
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var param: Int32 = 1
        for token in tokens {
            let pattern = "%" + Self.escapeLike(token) + "%"
            for _ in 0..<2 {
                sqlite3_bind_text(stmt, param, pattern, -1, transient)
                param += 1
            }
        }

        var out: [HistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let url = sqlite3_column_text(stmt, 0) else { continue }
            let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            out.append(HistoryEntry(url: String(cString: url), title: title, visitCount: Int(sqlite3_column_int64(stmt, 2))))
        }
        return out
    }

    private static func escapeLike(_ s: String) -> String {
        var out = ""
        for c in s {
            if c == "%" || c == "_" || c == "\\" { out.append("\\") }
            out.append(c)
        }
        return out
    }

    // MARK: - Ranking

    private static func isSearchResultsPage(_ url: String) -> Bool {
        guard let u = URL(string: url), let host = u.host()?.lowercased() else { return false }
        let path = u.path()
        return (host.contains("google.") && path == "/search")
            || (host.hasSuffix("bing.com") && path == "/search")
            || (host.hasSuffix("duckduckgo.com") && u.query()?.contains("q=") == true)
            // Buscas do ⌘T passam por unduck.link?q=… antes do redirecionamento.
            || (host.hasSuffix("unduck.link") && u.query()?.contains("q=") == true)
    }

    /// Domínio começando pela primeira palavra pesa mais (digitar "railway" acha railway.com);
    /// depois título e URL, número de visitas e, no empate, a URL mais curta.
    static func rank(_ entries: [HistoryEntry], tokens: [String], limit: Int) -> [HistoryEntry] {
        func score(_ e: HistoryEntry) -> Double {
            let url = URL(string: e.url)
            let host = (url?.host() ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
            let title = e.title.lowercased()
            var s = 0.0
            if let first = tokens.first, host.hasPrefix(first) {
                s += 6
                // A página inicial do site vence as internas ("railway" → railway.com).
                if (url?.path() ?? "/").count <= 1, url?.query() == nil { s += 4 }
            }
            for t in tokens {
                if host.contains(t) { s += 2 }
                if let r = title.range(of: t) {
                    let wordStart = r.lowerBound == title.startIndex
                        || !title[title.index(before: r.lowerBound)].isLetter
                    s += wordStart ? 2 : 1
                }
            }
            s += log2(Double(e.visitCount) + 1)
            s -= Double(e.url.count) / 200
            return s
        }

        // Ignora a mesma URL com e sem barra final.
        // Também ignora páginas de resultado de busca: o ⌘T já oferece buscar.
        var seen = Set<String>()
        let unique = entries.filter {
            !isSearchResultsPage($0.url)
                && seen.insert($0.url.hasSuffix("/") ? String($0.url.dropLast()) : $0.url).inserted
        }
        return Array(unique.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0))
    }
}
