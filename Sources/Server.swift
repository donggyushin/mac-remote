import CryptoKit
import Foundation
import Network

/// 리모컨 화면을 내주는 HTTP 서버이자, 누른 것을 받는 WebSocket 서버. 모두 main queue 에서 돈다.
/// 열쇠(주소의 `k`)를 아는 기기만 화면을 열고 명령을 보낼 수 있다.
final class Server {
    var onMessage: ([String: Any]) -> Void = { _ in }
    var onPhones: (Int) -> Void = { _ in }
    var greeting: () -> String = { "{}" }

    private let settings: Settings
    private let web: URL
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var phones = 0 { didSet { if phones != oldValue { onPhones(phones) } } }

    private final class Peer {
        let connection: NWConnection
        var buffer: [UInt8] = []
        var isPhone = false     // WebSocket 으로 바뀐 뒤
        var closing = false
        var heard = ProcessInfo.processInfo.systemUptime
        init(_ connection: NWConnection) { self.connection = connection }
    }

    init(settings: Settings, web: URL) {
        self.settings = settings
        self.web = web
    }

    /// 포트를 연다. 막 껐다 켜면 포트가 아직 묶여 있을 수 있어 몇 번 다시 해 본다.
    func start(tries: Int = 8, _ done: @escaping (String?) -> Void) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true      // 작은 움직임을 모으지 않고 바로 보낸다
        let port = settings.file.port
        let fail = { [weak self] (reason: String) in
            self?.listener?.cancel()
            self?.listener = nil
            guard tries > 1 else { return done("\(port)번 포트를 열지 못했습니다. \(reason)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.start(tries: tries - 1, done) }
        }
        do {
            let listener = try NWListener(using: NWParameters(tls: nil, tcp: tcp), on: NWEndpoint.Port(rawValue: port) ?? 8642)
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: done(nil)
                case .failed(let error): fail(error.localizedDescription)
                default: break
                }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            fail(error.localizedDescription)
        }
    }

    func broadcast(_ text: String) {
        for peer in peers.values where peer.isPhone { send(peer, 0x1, Array(text.utf8)) }
    }

    func dropAll() { peers.values.forEach { $0.connection.cancel() } }

    /// 1초마다 부른다. 말없이 사라진 아이폰(화면 잠금 · Wi-Fi 끊김)을 정리한다.
    func sweep() {
        let now = ProcessInfo.processInfo.systemUptime
        for peer in peers.values where now - peer.heard > (peer.isPhone ? 8 : 5) { peer.connection.cancel() }
    }

    // MARK: 연결

    private func accept(_ connection: NWConnection) {
        guard peers.count < 24 else { return connection.cancel() }
        let peer = Peer(connection)
        peers[ObjectIdentifier(peer)] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .failed: peer.connection.cancel()
            case .cancelled:
                self.peers[ObjectIdentifier(peer)] = nil
                self.phones = self.peers.values.filter(\.isPhone).count
            default: break
            }
        }
        connection.start(queue: .main)
        read(peer)
    }

    private func read(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self, weak peer] data, _, ended, error in
            guard let self, let peer else { return }
            if let data, !peer.closing {
                peer.buffer += data
                peer.heard = ProcessInfo.processInfo.systemUptime
                if peer.isPhone { self.frames(peer) } else { self.request(peer) }
            }
            if peer.closing { return }
            if ended || error != nil { peer.connection.cancel() } else { self.read(peer) }
        }
    }

    // MARK: HTTP

    private func request(_ peer: Peer) {
        guard let end = peer.buffer.firstRange(of: Array("\r\n\r\n".utf8)) else {
            if peer.buffer.count > 8_192 { peer.connection.cancel() }
            return
        }
        var lines = String(decoding: peer.buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        peer.buffer.removeSubrange(..<end.upperBound)
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[0] == "GET", let url = URLComponents(string: String(first[1])) else {
            return reply(peer, "400 Bad Request")
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        settings.refresh()
        let key = settings.file.key
        if url.path == "/icon.png" { return reply(peer, "200 OK", "image/png", file("icon.png")) }
        guard Self.same(url.queryItems?.first { $0.name == "k" }?.value ?? "", key) else {
            return reply(peer, "403 Forbidden", "text/html; charset=utf-8", file("denied.html"))
        }
        switch url.path {
        case "/":
            let page = String(decoding: file("index.html"), as: UTF8.self).replacingOccurrences(of: "{{KEY}}", with: key)
            reply(peer, "200 OK", "text/html; charset=utf-8", Data(page.utf8))
        case "/manifest.webmanifest":
            let manifest: [String: Any] = [
                "name": "맥 리모컨", "short_name": "맥 리모컨", "display": "standalone", "start_url": "/?k=\(key)",
                "background_color": "#100f0e", "theme_color": "#100f0e",
                "icons": [["src": "/icon.png", "sizes": "512x512", "type": "image/png"]],
            ]
            reply(peer, "200 OK", "application/manifest+json", (try? JSONSerialization.data(withJSONObject: manifest)) ?? Data())
        case "/check": reply(peer, "200 OK")
        case "/ws": upgrade(peer, headers)
        default: reply(peer, "404 Not Found")
        }
    }

    private func reply(_ peer: Peer, _ status: String, _ type: String = "text/plain; charset=utf-8", _ body: Data = Data()) {
        peer.closing = true
        let head = [
            "HTTP/1.1 \(status)", "Content-Type: \(type)", "Content-Length: \(body.count)", "Connection: close",
            "Cache-Control: no-store", "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff",
            "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
                + "img-src 'self'; manifest-src 'self'; connect-src 'self' ws:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
        ].joined(separator: "\r\n") + "\r\n\r\n"
        peer.connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                             completion: .contentProcessed { _ in peer.connection.cancel() })
    }

    private func file(_ name: String) -> Data { (try? Data(contentsOf: web.appendingPathComponent(name))) ?? Data() }

    /// 걸린 시간으로 열쇠를 한 글자씩 알아내지 못하게, 끝까지 견준다.
    private static func same(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        return a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: WebSocket (RFC 6455 에서 이 화면이 쓰는 만큼)

    private func upgrade(_ peer: Peer, _ headers: [String: String]) {
        guard headers["upgrade"]?.lowercased() == "websocket", headers["sec-websocket-version"] == "13",
              let key = headers["sec-websocket-key"] else { return reply(peer, "400 Bad Request") }
        // 다른 사이트의 화면은 붙지 못한다
        if let origin = headers["origin"], origin != "http://\(headers["host"] ?? "")" { return reply(peer, "403 Forbidden") }
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        let head = ["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
                    "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())"].joined(separator: "\r\n") + "\r\n\r\n"
        peer.connection.send(content: Data(head.utf8), completion: .idempotent)
        peer.isPhone = true
        phones = peers.values.filter(\.isPhone).count
        send(peer, 0x1, Array(greeting().utf8))
        frames(peer)
    }

    private func frames(_ peer: Peer) {
        while peer.buffer.count >= 2, !peer.closing {
            let bytes = peer.buffer, code = bytes[0] & 0x0f
            var length = Int(bytes[1] & 0x7f), start = 2
            if length == 126 {
                guard bytes.count >= 4 else { return }
                length = Int(bytes[2]) << 8 | Int(bytes[3])
                start = 4
            } else if length == 127 {
                return close(peer, 1009)
            }
            // 화면은 짧은 글만, 나누지 않고, 가려서(mask) 보낸다. 그 밖의 것은 받지 않는다
            guard bytes[0] & 0x80 != 0, bytes[1] & 0x80 != 0, [0x1, 0x8, 0x9, 0xa].contains(code) else { return close(peer, 1002) }
            guard length <= 8_192 else { return close(peer, 1009) }
            guard bytes.count >= start + 4 + length else { return }
            let payload = (0..<length).map { bytes[start + 4 + $0] ^ bytes[start + $0 % 4] }
            peer.buffer.removeFirst(start + 4 + length)
            switch code {
            case 0x1:
                if let message = try? JSONSerialization.jsonObject(with: Data(payload)) as? [String: Any] {
                    if message["t"] as? String == "ping" { send(peer, 0x1, Array(#"{"t":"pong"}"#.utf8)) } else { onMessage(message) }
                }
            case 0x8: close(peer, 1000)
            case 0x9: send(peer, 0xa, payload)
            default: break
            }
        }
    }

    private func close(_ peer: Peer, _ code: Int) {
        send(peer, 0x8, [UInt8(code >> 8), UInt8(code & 0xff)], last: true)
        peer.closing = true
    }

    private func send(_ peer: Peer, _ code: UInt8, _ payload: [UInt8], last: Bool = false) {
        let size: [UInt8] = payload.count < 126 ? [UInt8(payload.count)] : [126, UInt8(payload.count >> 8 & 0xff), UInt8(payload.count & 0xff)]
        peer.connection.send(content: Data([0x80 | code] + size + payload),
                             completion: .contentProcessed { _ in if last { peer.connection.cancel() } })
    }
}
