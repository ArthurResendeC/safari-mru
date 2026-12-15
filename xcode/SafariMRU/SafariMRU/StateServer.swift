import Foundation
import Network
import os.log

/// Servidor HTTP mínimo em 127.0.0.1, só para a extensão enviar estado e miniaturas.
///
/// Rotas:
///   POST /state  corpo: BrowserState      resposta: {"needThumbs": [ids]}
///   POST /thumb  corpo: {tabId, data}     resposta: {"ok": true}
///   GET  /ping                            resposta: {"ok": true}
///   GET  /debug                           resposta: último estado recebido
final class StateServer {
    static let port: UInt16 = 47823
    private static let log = Logger(subsystem: "SafariMRU", category: "server")

    private let store: TabStore
    private var listener: NWListener?
    /// Último corpo de /state recebido, para GET /debug.
    private var lastStateBody = Data("null".utf8)

    init(store: TabStore) {
        self.store = store
    }

    func start() {
        let params = NWParameters.tcp
        params.acceptLocalOnly = true
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        // Bind explícito no loopback IPv4: nada fora desta máquina alcança a porta.
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)

        do {
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    if case .failed(let error) = state {
                        Self.log.error("listener falhou: \(error.localizedDescription, privacy: .public)")
                        self?.listener?.cancel()
                        self?.listener = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.start() }
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            Self.log.error("não abriu a porta \(Self.port): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Conexões

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                var buffer = buffer
                if let data { buffer.append(data) }

                if let request = HTTPRequest(parsing: buffer) {
                    self.respond(to: request, on: connection)
                } else if isComplete || error != nil || buffer.count > 16 << 20 {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    private func respond(to request: HTTPRequest, on connection: NWConnection) {
        let (status, body) = route(request)
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: application/json\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        head += "Access-Control-Allow-Headers: *\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var response = Data(head.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func route(_ request: HTTPRequest) -> (String, Data) {
        let ok = Data(#"{"ok":true}"#.utf8)
        switch (request.method, request.path) {
        case ("OPTIONS", _):
            return ("204 No Content", Data())
        case ("GET", "/ping"):
            return ("200 OK", ok)
        case ("GET", "/debug"):
            return ("200 OK", lastStateBody)
        case ("POST", "/state"):
            guard let state = try? JSONDecoder().decode(BrowserState.self, from: request.body) else {
                return ("400 Bad Request", Data(#"{"error":"estado inválido"}"#.utf8))
            }
            lastStateBody = request.body
            let missing = store.apply(state)
            let body = (try? JSONSerialization.data(withJSONObject: ["needThumbs": missing])) ?? ok
            return ("200 OK", body)
        case ("POST", "/thumb"):
            struct Thumb: Decodable { let tabId: Int; let data: String }
            guard let thumb = try? JSONDecoder().decode(Thumb.self, from: request.body) else {
                return ("400 Bad Request", Data(#"{"error":"miniatura inválida"}"#.utf8))
            }
            store.setThumb(tabId: thumb.tabId, dataURL: thumb.data)
            return ("200 OK", ok)
        default:
            return ("404 Not Found", Data(#"{"error":"rota desconhecida"}"#.utf8))
        }
    }
}

/// Uma requisição HTTP/1.1 completa (cabeçalhos + corpo pelo Content-Length).
private struct HTTPRequest {
    let method: String
    let path: String
    let body: Data

    /// Devolve nil enquanto a requisição ainda não chegou inteira.
    init?(parsing buffer: Data) {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return nil }

        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.first?.split(separator: " ") ?? []
        guard requestLine.count >= 2 else { return nil }

        var length = 0
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                length = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }

        let bodyStart = headerEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return nil }

        method = String(requestLine[0])
        path = String(requestLine[1])
        body = buffer[bodyStart..<(bodyStart + length)]
    }
}
