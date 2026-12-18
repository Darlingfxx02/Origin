import Foundation

// Offline harness. No Spotify window, account, network or user journal is used.
private final class FakeSpotify: ImportDriver {
    var preview: [URL] = []
    var uploading: [URL] = []
    var batches = [Int]()
    var settled = 0
    var failures = Set<Int>()
    var cancelAfter: Int?
    var journal: URL
    init(_ url: URL) { journal = url }
    func library() async throws -> Int { 17 }
    func prepare(_ files: [URL], allowedTotals: ClosedRange<Int>) async throws {
        precondition(preview.isEmpty && settled == 0)
        precondition(allowedTotals.contains(17 + uploading.count))
        precondition(allowedTotals.contains(17 + max(uploading.count - 2,0)))
        precondition(uploading.allSatisfy { FileManager.default.fileExists(atPath:$0.path) })
        let folder = files[0].deletingLastPathComponent()
        precondition(uploading.allSatisfy { $0.deletingLastPathComponent() != folder })
        preview = files
    }
    func discardPreview(_ count: Int) async throws { fatalError("unexpected discard") }
    func send(_ count: Int, allowedTotals: ClosedRange<Int>, checkpoint: () async throws -> Void) async throws {
        precondition(count == preview.count)
        try await checkpoint()
        uploading += preview
        preview.removeAll()
        batches.append(count)
        let log = try JSONDecoder().decode(Checkpoint.self, from:Data(contentsOf:journal))
        precondition(log.submitted.isEmpty && log.uncertain.count == uploading.count)
        precondition(log.preparedHashes?.count == uploading.count)
        if cancelAfter == batches.count { throw CancellationError() }
    }
    func settle(previous: Int, count: Int, progress: (Int) -> Void) async throws -> Int {
        precondition(previous == 17 && count == uploading.count && settled == 0)
        precondition(uploading.allSatisfy { FileManager.default.fileExists(atPath:$0.path) })
        settled += 1
        progress(count)
        progress(count - failures.count)
        return count - failures.count
    }
    func visibleMatches(_ files: [URL]) async throws -> Set<Int> {
        precondition(files == uploading)
        return Set(files.indices).subtracting(failures)
    }
}

@main struct PipelineTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory:true)
        try fm.createDirectory(at:base,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:base) }
        let root = base.appendingPathComponent("batches",isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        let tracks = (0..<116).map { Recording(id:"\($0)",title:"demo \($0)",artist:"example",storage:"01",oid:"test-\($0)",bytes:12,durationMs:126000) }
        func load(_ group: [Recording], _ dir: URL) async throws -> [URL] {
            try group.map { item in
                let url = dir.appendingPathComponent("demo [\(item.id)].mp3")
                try Data(item.id.utf8).write(to:url)
                return url
            }
        }
        let journal = base.appendingPathComponent("queue.json")
        let m = ImportState(journal:journal)
        let driver = FakeSpotify(journal)
        driver.failures = [12,16,20,21,22,23,24,25,26,27,28]
        try await m.run(tracks, test:false, driver:driver,root:root,load:load)
        precondition(driver.batches == Array(repeating:10,count:11) + [6] && driver.settled == 1)
        precondition(m.received.count == 105 && m.ledger.submitted.count == 105)
        precondition(m.unconfirmed == Set(driver.failures.map { tracks[$0].id }))
        precondition(m.ledger.uncertain.isEmpty && m.finished)
        let remaining = try fm.contentsOfDirectory(atPath:root.path)
        precondition(remaining.isEmpty)

        var snapshot = CloudSnapshot(count:2)
        snapshot.add(["1","demo 1","Ошибка импорта. • Повтори попытку.","2:06"],imported:false,progress:false)
        snapshot.add(["2","demo 2","Обработка • артист","2:06"],imported:true,progress:false)
        snapshot.add(["3","demo 3","2:06"],imported:true,progress:true)
        snapshot.add(["4","demo 4","2:06"],imported:false,progress:false)
        precondition(snapshot.completed.isEmpty && snapshot.processing.count == 2 && snapshot.failed.count == 1)
        var transition = CloudSnapshot(count:10)
        transition.add(["demo 2","Import failed","2:06"],imported:true,progress:false)
        transition.add(["demo 3","Ошибка импорта.","2:06"],imported:false,progress:false)
        precondition(transition.successfulCount == 9 && transition.failed.count == 2)
        precondition(m.reviewFailures(tracks,snapshot:snapshot).map(\.id) == ["1"])
        let unchanged = try JSONDecoder().decode(Checkpoint.self, from:Data(contentsOf:journal))
        precondition(unchanged.submitted.contains("test-1"))
        snapshot.add(["1","demo 1","2:06"],imported:true,progress:false)
        precondition(snapshot.retryCandidates(tracks).isEmpty)
        m.resolve(retry:[tracks[1]])
        precondition(!m.ledger.submitted.contains("test-1"))
        precondition(SpotifyUI.canContinue(["Добавленные файлы","Импортировать","Загружаем…","Обработка"]))
        precondition(!SpotifyUI.canContinue(["Импортировать","Импорт в медиатеку","1 из 10"]))
        precondition(!SpotifyUI.canContinue(["Выбрать файлы"]))

        let interrupted = base.appendingPathComponent("interrupted.json")
        let run = ImportState(journal:interrupted)
        let cancelled = FakeSpotify(interrupted)
        cancelled.cancelAfter = 2
        do {
            try await run.run(tracks,test:false,driver:cancelled,root:root,load:load)
            fatalError("cancellation ignored")
        } catch is CancellationError {}
        let restart = ImportState(journal:interrupted)
        try restart.reset(identity:nil)
        precondition(restart.blocked && restart.ledger.uncertain.count == 20 && restart.ledger.submitted.isEmpty)
        let dirs = try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
        precondition(dirs.count == 2)
        for folder in dirs {
            // Foundation enumerates the system temporary directory via /private/var.
            let files = try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
                .map { $0.resolvingSymlinksInPath() }
            precondition(restart.ledger.verifiedBatch(files,among:tracks)?.count == 10)
        }
        print("Mac offline: 116 files, 12 handoffs, one final check, 11 exceptions, interrupted recovery OK")
    }
}
