import Foundation
import CryptoKit

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Recording: Codable, Identifiable {
    let id, title, artist, storage, oid: String
    let bytes: Int
    var durationMs: Int? = nil
    var album: String? = nil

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
    // Keep AX table scans bounded even for very large libraries.
    static let batchesPerFolder = 12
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
    // Pre-0.5.2 journals have only the original git blob hashes.
    var preparedHashes: [String:String]?
    static func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
            .map {String(format:"%02x",$0)}.joined()
    }
    // A reset journal has no prepared hashes. In that case only the original
    // catalog blobs can establish which tracks were in an old cache directory.
    func verifiedBatch(_ files: [URL], among tracks: [Recording]) -> [(Recording,URL)]? {
        guard (1...BatchPlan.limit).contains(files.count),
              uncertain.isEmpty || files.count <= uncertain.count else { return nil }
        var result = [(Recording,URL)](), seen = Set<String>()
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            guard let t = tracks.first(where: { name.hasSuffix("[\($0.id)]") }),
                  (uncertain.isEmpty || uncertain.contains(t.oid)), seen.insert(t.oid).inserted,
                  file.resolvingSymlinksInPath().path == file.path,
                  let info = try? file.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= 160 * 1024 * 1024 else { return nil }
            if !uncertain.isEmpty, let hash = preparedHashes?[t.oid] {
                guard (try? Self.digest(file)) == hash else { return nil }
            } else {
                guard size == t.bytes, let blob = try? Data(contentsOf: file, options: .mappedIfSafe),
                      (try? t.verify(blob)) == file.pathExtension else { return nil }
            }
            result.append((t,file))
        }
        if !uncertain.isEmpty {
            let exact = stride(from: 0, to: uncertain.count, by: BatchPlan.limit).contains { i in
                Set(uncertain[i..<min(uncertain.count, i + BatchPlan.limit)]) == seen
            }
            guard exact else { return nil }
        }
        return result
    }
    // A picker directory may now contain several submitted groups. Still
    // require the complete, hash-verified membership of each group separately.
    func verifiedGroups(_ files: [URL], among tracks: [Recording]) -> [(Recording,URL)] {
        guard !uncertain.isEmpty else { return verifiedBatch(files, among: tracks) ?? [] }
        let byHash = Dictionary(grouping: tracks, by: \.oid)
        let byID = Dictionary(grouping: files) { file in
            file.deletingPathExtension().lastPathComponent.split(separator: "[").last.map(String.init)
        }
        var matches = [(Recording,URL)]()
        for i in stride(from: 0, to: uncertain.count, by: BatchPlan.limit) {
            let batch = uncertain[i..<min(i + BatchPlan.limit, uncertain.count)]
            let songs = batch.compactMap { byHash[$0]?.first }
            let paths = songs.flatMap { byID[$0.id + "]"] ?? [] }
            if songs.count == batch.count, paths.count == songs.count,
               let group = verifiedBatch(paths, among: songs) { matches += group }
        }
        return matches
    }
    // Only the live run that submitted these batches can append another one.
    // On restart the caller has no in-memory history and must reconcile first.
    mutating func beforePress(_ group: [Recording], following sent: [String] = []) throws {
        let hashes = group.map(\.oid)
        guard uncertain == sent, sent.count % BatchPlan.limit == 0,
              (1...BatchPlan.limit).contains(group.count), Set(hashes).count == group.count,
              Set(hashes).isDisjoint(with: submitted + uncertain) else {
            throw Problem("Эта партия уже передавалась. Сначала сверьте «Добавленные файлы».")
        }
        uncertain += hashes
    }
    mutating func accepted(confirmed: Set<String>? = nil) {
        submitted += uncertain.filter { confirmed?.contains($0) ?? true }
        uncertain = []
        preparedHashes = nil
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

    // The filter only reads a verified blob through stdin. Keep an unmodified
    // download available on unsupported formats or if preparation fails.
    static func prepared(_ file: URL, track: Recording, executable: URL) throws -> URL {
        let ext = file.pathExtension
        guard ["mp3","m4a","aac"].contains(ext) else { return file }
        let task = Process(), pipe = Pipe()
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        task.executableURL = executable
        task.arguments = ["--prepare-import",track.id]
        task.standardInput = input
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0, bytes.starts(with:"ID3".utf8) else { return file }
        let copy = file.deletingPathExtension().appendingPathExtension("mp3")
        if file == copy {
            try bytes.write(to: copy, options: .atomic)
        } else {
            try bytes.write(to: copy, options: .withoutOverwriting)
            try FileManager.default.removeItem(at:file)
        }
        return copy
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
        let original = try track.save(Data(contentsOf: file, options: .mappedIfSafe), in: folder)
        guard Bundle.main.bundleIdentifier == "app.origin.spotifyimport",
              let exe = Bundle.main.executableURL, exe.lastPathComponent == "Origin",
              Bundle.main.privateFrameworksURL.map({ FileManager.default.fileExists(atPath: $0.appendingPathComponent("libOriginKit.dylib").path) }) == true else { return original }
        return try Self.prepared(original,track:track,executable:exe)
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
