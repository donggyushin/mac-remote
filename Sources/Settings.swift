import Foundation

struct Link: Codable, Equatable {
    var name: String
    var url: String
}

/// 포트 · 열쇠 · 바로가기를 담은 설정 파일. 사람이 직접 고칠 수 있게 JSON 으로 둔다.
final class Settings {
    struct File: Codable {
        var port: UInt16 = 8642
        var key: String = File.newKey()
        var links: [Link] = [
            Link(name: "유튜브", url: "https://www.youtube.com"),
            Link(name: "넷플릭스", url: "https://www.netflix.com"),
            Link(name: "티빙", url: "https://www.tving.com"),
            Link(name: "쿠팡플레이", url: "https://www.coupangplay.com"),
            Link(name: "웨이브", url: "https://www.wavve.com"),
            Link(name: "디즈니+", url: "https://www.disneyplus.com"),
        ]

        static func newKey() -> String {
            let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
            return Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    enum Problem: LocalizedError {
        case weakKey
        var errorDescription: String? { "설정 파일의 key 는 영문 · 숫자 · - · _ 로 16자 이상이어야 합니다." }
    }

    let url: URL
    private(set) var file: File
    private(set) var problem: String?
    private var stamp: Date?

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            file = try Self.read(url)
        } else {
            file = File()
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try save()
        }
        stamp = modified()
    }

    /// 파일이 바뀌었으면 다시 읽는다. 오타가 있으면 앞서 읽은 값을 그대로 쓴다.
    func refresh() {
        let now = modified()
        guard now != stamp else { return }
        stamp = now
        do {
            file = try Self.read(url)
            problem = nil
        } catch {
            problem = "설정 파일을 읽지 못했습니다. \(error.localizedDescription)"
        }
    }

    func renewKey() throws {
        file.key = File.newKey()
        try save()
        stamp = modified()
    }

    private static func read(_ url: URL) throws -> File {
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        guard file.key.wholeMatch(of: #/[A-Za-z0-9_-]{16,}/#) != nil else { throw Problem.weakKey }
        return file
    }

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try encoder.encode(file).write(to: url, options: .atomic)
        // 열쇠가 들어 있으므로 본인만 읽게 한다
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
