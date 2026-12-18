import Foundation
import CryptoKit

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Recording: Codable, Identifiable {
    let id, title, artist, storage, oid: String
    let bytes: Int

    var source: URL {
        get throws {
            guard id.range(of: #"^[0-9]{1,16}$"#, options: .regularExpression) != nil,
                  storage.range(of: #"^[0-9]{2}$"#, options: .regularExpression) != nil,
                  bytes > 0, bytes <= 100 * 1024 * 1024,
                  let url = URL(string: "https://raw.githubusercontent.com/fcensor-data/FkCensorData_\(storage)/refs/heads/main/tracks/\(id)")
            else { throw Problem("Некорректная запись каталога.") }
            return url
        }
    }

    func verify(_ data: Data) throws -> String {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(bytes)\0".utf8))
        hash.update(data: data)
        guard data.count == bytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == oid
        else { throw Problem("Не совпадает размер или хеш «\(title)». Обновите каталог.") }
        let head = [UInt8](data.prefix(12))
        if head.starts(with: "ID3".utf8) || (head.count >= 2 && head[0] == 255 && head[1] & 224 == 224 && head[1] & 6 != 0) { return "mp3" }
        if head.starts(with: "fLaC".utf8) { return "flac" }
        if head.starts(with: "OggS".utf8) { return "ogg" }
        if head.dropFirst(4).starts(with: "ftyp".utf8) { return "m4a" }
        if head.starts(with: "RIFF".utf8) && head.dropFirst(8).starts(with: "WAVE".utf8) { return "wav" }
        if head.count >= 2 && head[0] == 255 && head[1] & 246 == 240 { return "aac" }
        throw Problem("Неизвестный формат «\(title)».")
    }

    func save(_ data: Data, in folder: URL) throws -> URL {
        let ext = try verify(data)
        let text = (artist + " — " + title).components(separatedBy:
            CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
        var name = String(text.prefix(100))
        while name.utf8.count > 180 { name.removeLast() }
        let file = folder.appendingPathComponent("\(name) [\(id)].\(ext)")
        try data.write(to: file, options: .withoutOverwriting)
        return file
    }
}

struct LibraryIndex: Decodable {
    let revision: String
    let rows: [Recording]

    static func manualSelection(_ text: String) throws -> URL {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ".")
        guard text.utf8.count < 4096, fields.count == 4, fields[0] == "Origin1",
              fields.dropFirst().allSatisfy({ $0.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil }),
              let local = URL(string: "origin-import://queue/" + fields.dropFirst().joined(separator: "/"))
        else { throw Problem("Скопируйте код очереди на сайте Origin.") }
        return local
    }

    // A bit per row in this exact snapshot. No caller-supplied path, URL, token or title.
    func decode(_ url: URL) throws -> [Recording] {
        let invalid = Problem("Очередь не соответствует каталогу. Откройте свежую версию Origin и повторите выбор.")
        guard url.absoluteString.utf8.count < 4096,
              url.scheme == "origin-import", url.host == "queue", url.user == nil,
              url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              url.pathComponents.count == 4, url.pathComponents[1] == revision,
              let expected = Int(url.pathComponents[2]), expected > 0 else { throw invalid }
        var encoded = url.lastPathComponent.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded += "=" }
        guard let bits = Data(base64Encoded: encoded), bits.count == (rows.count+7)/8 else { throw invalid }
        let selected = rows.indices.filter { bits[$0/8] & (1 << ($0%8)) != 0 }.map { rows[$0] }
        guard selected.count == expected, bits.reduce(0, { $0 + $1.nonzeroBitCount }) == expected
        else { throw invalid }
        var seen = Set<String>()
        return selected.filter { seen.insert($0.oid).inserted }
    }
}

struct BatchPlan {
    static let limit = 10
    let groups: [[Recording]]
    init(_ tracks: [Recording]) {
        groups = stride(from: 0, to: tracks.count, by: Self.limit).map {
            Array(tracks[$0..<min(tracks.count, $0 + Self.limit)])
        }
    }
}

// Stop automatic retries at the point where Spotify could already have accepted a batch.
struct Checkpoint: Codable {
    var submitted: [String] = []
    var uncertain: [String] = []
    mutating func beforePress(_ group: [Recording]) throws {
        guard uncertain.isEmpty, group.allSatisfy({ !submitted.contains($0.oid) }) else {
            throw Problem("Эта партия уже передавалась. Сначала сверьте «Добавленные файлы».")
        }
        uncertain = group.map(\.oid)
    }
    mutating func accepted() {
        submitted += uncertain
        uncertain = []
    }
}

final class Fetcher: NSObject, URLSessionTaskDelegate {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func receive(_ track: Recording, in folder: URL) async throws -> URL {
        let source = try track.source
        let (file, response) = try await session.download(from: source)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == source,
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == track.bytes else {
            throw Problem("Файл «\(track.title)» недоступен или изменился.")
        }
        try Task.checkCancellation()
        return try track.save(Data(contentsOf: file, options: .mappedIfSafe), in: folder)
    }
    // Keep requests bounded and preserve catalog order regardless of completion order.
    func receiveBatch(_ tracks: [Recording], in folder: URL) async throws -> [URL] {
        guard (1...BatchPlan.limit).contains(tracks.count) else { throw Problem("Проверьте размер партии.") }
        _ = session // Initialize before starting concurrent tasks.
        return try await withThrowingTaskGroup(of: (Int,URL).self) { group in
            var result: [Int:URL] = [:]
            var next = 0
            while next < min(3,tracks.count) {
                let i = next
                group.addTask { (i, try await self.receive(tracks[i], in:folder)) }
                next += 1
            }
            while let (i,file) = try await group.next() {
                try Task.checkCancellation()
                result[i] = file
                if next < tracks.count {
                    let j = next
                    group.addTask { (j, try await self.receive(tracks[j], in:folder)) }
                    next += 1
                }
            }
            guard result.count == tracks.count else { throw Problem("Партия загружена не полностью.") }
            return tracks.indices.compactMap { result[$0] }
        }
    }
    func close() { session.invalidateAndCancel() }
}
