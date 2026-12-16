import Foundation

/// Modo de prefixo do ⌘T: "gh foo" abre `url` com %s trocado pela busca codificada.
struct CommandMode: Decodable, Equatable {
    let label: String
    let url: String
}

/// Lógica pura da barra do ⌘T (sem AppKit), portada do command_parse.lua do safari-arc-kit.
enum CommandParse {
    /// Uma aba aberta, com o contexto que o ranking usa.
    struct Candidate: Equatable {
        let tab: TabInfo
        let windowId: Int
        /// Posição na ordem de uso da janela (0 = aba ativa).
        let mruPosition: Int
        let inFocusedWindow: Bool
    }

    static func trim(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Separa o prefixo de modo do resto. "gh foo" → ("gh", "foo"); "gh" → ("gh", "");
    /// "ghost" ou um prefixo desconhecido → (nil, texto).
    static func split(_ query: String, modes: [String: CommandMode]) -> (mode: String?, rest: String) {
        let q = trim(query)
        guard let space = q.firstIndex(where: \.isWhitespace) else {
            return modes[q.lowercased()] != nil ? (q.lowercased(), "") : (nil, q)
        }
        let word = q[..<space].lowercased()
        guard modes[word] != nil else { return (nil, q) }
        return (word, trim(String(q[space...])))
    }

    private static let schemeURL = #/^[A-Za-z][A-Za-z0-9+.\-]*:\/\/\S+$/#
    private static let ipv4 = #/^\d+\.\d+\.\d+\.\d+$/#
    private static let domain = #/^[A-Za-z0-9\-]+\.[A-Za-z0-9.\-]*[A-Za-z][A-Za-z0-9\-]*$/#
    private static let tld = #/\.[A-Za-z]{2,}$/#

    /// Texto que parece endereço: com esquema, localhost, IPv4 ou domínio com TLD.
    static func isURL(_ text: String) -> Bool {
        let t = trim(text)
        if t.isEmpty || t.contains(where: \.isWhitespace) { return false }
        if t.wholeMatch(of: schemeURL) != nil { return true }
        let host = String(t.prefix { !"/:?#".contains($0) })
        if host.isEmpty { return false }
        if host.lowercased() == "localhost" { return true }
        if host.wholeMatch(of: ipv4) != nil { return true }
        return host.wholeMatch(of: domain) != nil && host.firstMatch(of: tld) != nil
    }

    static func toURL(_ text: String) -> String {
        let t = trim(text)
        if t.firstMatch(of: #/^[A-Za-z][A-Za-z0-9+.\-]*:\/\//#) != nil { return t }
        if t.lowercased().hasPrefix("localhost") || t.firstMatch(of: #/^\d+\.\d+\.\d+\.\d+/#) != nil {
            return "http://" + t
        }
        return "https://" + t
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")

    /// Percent-encoding de tudo que não é "unreserved" (RFC 3986), em UTF-8.
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    /// Busca pelo unduck (https://unduck.link): bangs do DuckDuckGo (`!gh foo`) resolvidas
    /// no navegador, sem passar pelo servidor do DDG. Sem bang, cai no Google.
    static func searchURL(_ text: String) -> String {
        "https://unduck.link?q=" + encode(trim(text))
    }

    static func modeURL(_ mode: CommandMode, _ text: String) -> String {
        mode.url.replacingOccurrences(of: "%s", with: encode(trim(text)))
    }

    /// Abas que contêm todas as palavras da busca, das mais relevantes para as menos.
    /// Título no começo de palavra vale 3, no meio 2, URL 1; as 5 mais recentes
    /// da janela em foco ganham +2.
    static func rank(_ candidates: [Candidate], query: String) -> [Candidate] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.isEmpty { return [] }

        var scored: [(Candidate, Int)] = []
        for c in candidates {
            let title = c.tab.title.lowercased()
            let url = c.tab.url.lowercased()
            var total = 0
            var matched = true
            for token in tokens {
                guard let s = score(title, token, start: 3, middle: 2) ?? score(url, token, start: 1, middle: 1) else {
                    matched = false
                    break
                }
                total += s
            }
            guard matched else { continue }
            if c.inFocusedWindow, c.mruPosition < 5 { total += 2 }
            scored.append((c, total))
        }

        scored.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.inFocusedWindow != b.0.inFocusedWindow { return a.0.inFocusedWindow }
            if a.0.mruPosition != b.0.mruPosition { return a.0.mruPosition < b.0.mruPosition }
            return a.0.tab.index < b.0.tab.index
        }
        return scored.map(\.0)
    }

    private static func score(_ field: String, _ token: String, start: Int, middle: Int) -> Int? {
        guard let range = field.range(of: token) else { return nil }
        if range.lowerBound == field.startIndex { return start }
        let previous = field[field.index(before: range.lowerBound)]
        return previous.isWhitespace || previous.isPunctuation || previous.isSymbol ? start : middle
    }
}
