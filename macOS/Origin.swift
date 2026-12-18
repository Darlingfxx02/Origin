import ApplicationServices
import AppKit
import Combine

protocol ImportDriver {
    func library() async throws -> Int
    func prepare(_ files: [URL], allowedTotals: ClosedRange<Int>) async throws
    func discardPreview(_ count: Int) async throws
    func send(_ count: Int, allowedTotals: ClosedRange<Int>, checkpoint: () async throws -> Void) async throws
    func settle(previous: Int, count: Int, progress: (Int) -> Void) async throws -> Int
    func visibleMatches(_ files: [URL]) async throws -> Set<Int>
}
extension SpotifyDriver: ImportDriver {}

@MainActor
final class ImportState: ObservableObject {
    @Published var migrating = false
    @Published var tracks = [Recording]()
    @Published var status =
        "Войдите через браузер. Origin сверит названия, исполнителей, альбомы и длительность на этом Mac."
    @Published var matches = [Candidate]()
    @Published var chosen = Set<String>()
    @Published var cleanup = false
    @Published var checked = Set<String>()
    @Published var received = Set<String>()
    private(set) var unconfirmed = Set<String>()
    @Published var removed = Set<String>()
    @Published var account = ""
    @Published var confirmRemoval = false
    @Published var confirmRescan = false
    @Published var details = false
    @Published var locked = false
    private var identity: String?
    var recommended: Set<String> { Set(matches.filter { !$0.check }.map(\.id)) }
    var review: [Candidate] { matches.filter { received.contains($0.id) && !$0.check } }
    var verified: [Candidate] { Candidate.eligible(matches, received: received, checked: checked) }
    var reviewing: Bool { cleanup && finished && !review.isEmpty }
    @Published var busy = false
    @Published var finished = false
    @Published var trusted = AXIsProcessTrusted()
    @Published var complete = 0
    @Published var blocked = false
    @Published var batch = ""
    var didHandOff: (([String]) -> Void)?
    var task: Task<Void, Never>?
    private(set) var ledger = Checkpoint()
    private let journalOverride: URL?
    init(journal: URL? = nil) { journalOverride = journal }
    private var journal: URL {
        if let journalOverride { return journalOverride }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Origin/spotify-queue" + (identity.map { "-" + $0 } ?? "") + ".json")
    }
    private func persist(_ snapshot: Checkpoint) throws {
        try FileManager.default.createDirectory(
            at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: journal, options: .atomic)
        ledger = snapshot
    }
    func reset(identity: String?) throws {
        self.identity = identity
        chosen = []
        checked = []
        removed = []
        received = []
        unconfirmed = []
        matches = []
        tracks = []
        complete = 0
        batch = ""
        account = ""
        finished = false
        blocked = false
        cleanup = false
        locked = false
        ledger = Checkpoint()
        if FileManager.default.fileExists(atPath: journal.path) {
            ledger = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: journal))
        }
        blocked = !ledger.uncertain.isEmpty
    }
    private let warning =
        "Предыдущая отправка не подтверждена. Сверьте «Добавленные файлы» в Spotify перед повторным выбором."
    func select(_ ids: Set<String>) {
        guard !busy && !locked && !finished else { return }
        chosen = ids
        tracks = matches.filter { ids.contains($0.id) }.map(\.recording)
        if ids.isDisjoint(with: recommended) { cleanup = false }
    }
    func scan() {
        guard !busy else { return }
        busy = true
        batch = ""
        status = "Разрешите чтение библиотеки в браузере…"
        task = Task {
            defer {
                busy = false
                task = nil
            }
            do {
                let api = try await SpotifyAPI.signIn(edit: false)
                let user = try await api.profile()
                let uid = try user.identity
                let likes = try await api.liked { done, total in
                    self.status = "Получено из Spotify — \(done) из \(total)"
                }
                guard let resources = Bundle.main.resourceURL else { throw Problem("Не найден каталог Origin.") }
                status = "Ищем совпадения на этом Mac…"
                let found = try await Task.detached { try Candidate.match(likes, resources: resources) }.value
                try Task.checkCancellation()
                try reset(identity: uid)
                account = user.display_name ?? "Spotify"
                let prior = Set(ledger.submitted)
                matches = found.filter { !prior.contains($0.recording.oid) }
                chosen = recommended
                tracks = matches.filter { chosen.contains($0.id) }.map(\.recording)
                status = blocked ? warning : "Проверено лайков — \(likes.count). "
                if !blocked {
                    status +=
                        found.isEmpty
                        ? "В каталоге совпадений нет."
                        : "Совпадений — \(recommended.count). Нужно проверить — \(matches.count - recommended.count)."
                    if found.count > matches.count {
                        status += " Ранее передано — \(found.count - matches.count)."
                    }
                }
            } catch {
                status = Task.isCancelled ? "Сверка отменена." : error.localizedDescription
            }
        }
    }
    func changeLikes(restore: Bool) {
        guard !busy, !blocked, reviewing, let uid = identity else { return }
        let ids = restore ? Array(removed) : verified.map(\.original.spotify).filter { !removed.contains($0) }
        guard !ids.isEmpty else { return }
        busy = true
        status = "Разрешите изменение избранного в браузере. Войдите в тот же аккаунт Spotify."
        task = Task {
            defer {
                busy = false
                task = nil
            }
            do {
                let api = try await SpotifyAPI.signIn(edit: true)
                var changed = 0
                try await api.update(ids, for: uid, restore: restore) { confirmed in
                    changed += confirmed.count
                    if restore { self.removed.subtract(confirmed) } else { self.removed.formUnion(confirmed) }
                    self.status = "Spotify принял изменения — \(changed) из \(ids.count)."
                }
                if restore { removed.subtract(ids) }
                checked = []
                status =
                    (restore ? "Возвращено в любимые — " : "Снято лайков — ")
                    + "\(changed). Плейлисты не изменены."
            } catch {
                status =
                    (Task.isCancelled ? "Операция остановлена." : error.localizedDescription)
                    + " Снято лайков за эту сессию — \(removed.count). Проверьте избранное в Spotify."
            }
        }
    }
    func paste(_ text: String) {
        guard !busy else { return }
        do { open(try LibraryIndex.manualSelection(text)) } catch { status = error.localizedDescription }
    }
    func open(_ url: URL) {
        guard !busy, !migrating, removed.isEmpty, !reviewing else { return }
        do {
            guard let file = Bundle.main.url(forResource: "replacements", withExtension: "json")
            else { throw Problem("Не найден каталог Origin.") }
            let index = try JSONDecoder().decode(LibraryIndex.self, from: Data(contentsOf: file))
            let selection = try index.decode(url)
            try reset(identity: nil)
            let prior = Set(ledger.submitted)
            tracks = selection.filter { !prior.contains($0.oid) }
            finished = tracks.isEmpty
            status =
                blocked
                ? warning
                : finished
                    ? "Все выбранные треки уже переданы с этого Mac."
                    : "Очередь с сайта. Проверьте аккаунт в Spotify. Лайки и плейлисты останутся без изменений."
            if selection.count > tracks.count && !finished {
                status += " Уже передано — \(selection.count - tracks.count)."
            }
        } catch { status = error.localizedDescription }
    }
    func acceptMigration(_ selected:[Recording]) {
        guard !busy, !reviewing, removed.isEmpty, !selected.isEmpty else {return}
        do {
            try reset(identity:nil)
            let prior=Set(ledger.submitted)
            tracks=selected.filter{!prior.contains($0.oid)}
            finished=tracks.isEmpty
            status=blocked ? warning : finished ? "Эти файлы уже переданы с этого Mac." :
                "Из Яндекс Музыки · \(tracks.count) треков. Проверьте версии и аккаунт Spotify. Импортируйте только записи, на которые у вас есть права."
        }catch {status=error.localizedDescription}
    }
    // An older version could clear the journal after a partial upload. Only
    // suggest recovery for a reset account with verified files AND visible hits.
    // No disk or queue changes until the user confirms the existing review.
    func recoverCachedBatch(_ tracks: [Recording], using driver: SpotifyDriver, afterReset: Bool = false) async throws -> [Recording] {
        let fm = FileManager.default
        if afterReset {
            guard identity != nil, fm.fileExists(atPath: journal.path),
                  ledger.uncertain.isEmpty, ledger.submitted.isEmpty else { return [] }
        } else if ledger.uncertain.isEmpty { return [] }
        let root = try fm.url(for:.cachesDirectory,in:.userDomainMask,appropriateFor:nil,create:false)
            .appendingPathComponent("app.origin.spotifyimport/Batches",isDirectory:true)
        guard fm.fileExists(atPath: root.path) else { return [] }
        var matches = [String: (Recording,URL)]()
        for folder in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) where folder.lastPathComponent.hasPrefix("Origin-") {
            try Task.checkCancellation()
            guard folder.resolvingSymlinksInPath().path == folder.path,
                  let files = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
            else { continue }
            let group = ledger.verifiedGroups(files, among: tracks)
            if group.isEmpty { continue }
            if afterReset {
                guard try await driver.library() > 0 else { return [] }
                let hits = try await driver.visibleMatches(group.map { $0.1 })
                if hits.isEmpty { continue }
                try ledger.beforePress(group.map { $0.0 })
                blocked = true
                return group.indices.filter { hits.contains($0) }.map { group[$0].0 }
            }
            for item in group { matches[item.0.oid] = item }
        }
        let cached = ledger.uncertain.compactMap { matches[$0] }
        let hits = try await driver.visibleMatches(cached.map { $0.1 })
        return cached.indices.filter { hits.contains($0) }.map { cached[$0].0 }
    }

    // Old releases sometimes counted device-only failures as successful.
    // Stage corrections in memory and persist them only on explicit approval.
    func reviewFailures(_ tracks: [Recording], snapshot: CloudSnapshot) -> [Recording] {
        let failures = snapshot.retryCandidates(tracks.filter { ledger.submitted.contains($0.oid) })
        if !failures.isEmpty { blocked = true }
        return failures
    }

    func resolve(_ confirmed: [Recording] = [], retry: [Recording] = []) {
        do {
            var verified = ledger
            let failures = Set(retry.map(\.oid))
            verified.submitted.removeAll { failures.contains($0) }
            verified.accepted(confirmed:Set(confirmed.map(\.oid)))
            try persist(verified)
            try reset(identity: identity)
            status = "Проверьте очередь перед продолжением."
        } catch { status = error.localizedDescription }
    }

    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if !trusted,
            let link = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        {
            NSWorkspace.shared.open(link)
        }
    }

    // The picker remembers a directory. Only expose a batch after it is ready,
    // and never move or replace a file once Spotify has seen its path.
    func run(_ pending: [Recording], test: Bool, driver: ImportDriver, root: URL,
             load: @escaping ([Recording],URL) async throws -> [URL]) async throws {
        let fm = FileManager.default
        let groups = BatchPlan(pending).groups
        guard !groups.isEmpty else { return }
        let previous = try await driver.library()
        let folders = groups.map { _ in root.appendingPathComponent(".stage-" + UUID().uuidString, isDirectory:true) }
        var picker = root
        var presented = [URL: [String:URL]]()
        var sent = [String](), files = [URL]()
        var created = Set<Int>()
        defer {
            let protected = Set(ledger.uncertain)
            for i in created { try? fm.removeItem(at: folders[i]) }
            for (folder, items) in presented {
                if test || protected.isDisjoint(with: items.keys) {
                    try? fm.removeItem(at: folder)
                } else {
                    for (oid, file) in items where !protected.contains(oid) { try? fm.removeItem(at:file) }
                }
            }
        }
        try await withThrowingTaskGroup(of: [URL].self) { loader in
            func schedule(_ i: Int) throws {
                try Task.checkCancellation()
                let dir = folders[i], group = groups[i]
                try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                created.insert(i)
                loader.addTask { try await load(group,dir) }
            }
            try schedule(0)
            for (i, group) in groups.enumerated() {
                try Task.checkCancellation()
                batch = (test ? "Проверка" : "Партия") + " \(i+1) из \(groups.count) · \(group.count) шт."
                status = test ? "Готовим проверку…" : "Готовим файлы для Spotify…"
                guard let loaded = try await loader.next(), loaded.count == group.count,
                      folders[i].resolvingSymlinksInPath().path == folders[i].path,
                      loaded.allSatisfy({ $0.deletingLastPathComponent().path == folders[i].path && $0.resolvingSymlinksInPath().path == $0.path }),
                      SpotifyUI.selectionIsExact(try fm.contentsOfDirectory(at:folders[i], includingPropertiesForKeys:nil, options:.skipsHiddenFiles), loaded)
                else { throw Problem("Во временной папке не совпал состав партии.") }
                if i.isMultiple(of: BatchPlan.batchesPerFolder) {
                    picker = root.appendingPathComponent("Origin-" + UUID().uuidString, isDirectory:true)
                    try fm.createDirectory(at:picker, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
                    presented[picker] = [:]
                }
                guard picker.resolvingSymlinksInPath().path == picker.path else { throw Problem("Папка импорта изменилась.") }
                var urls = [URL]()
                for (song, file) in zip(group, loaded) {
                    let dest = picker.appendingPathComponent(file.lastPathComponent)
                    try fm.moveItem(at:file, to:dest)
                    presented[picker]?[song.oid] = dest
                    urls.append(dest)
                }
                if i + 1 < groups.count { try schedule(i+1) }
                try Task.checkCancellation()
                status = "Сверяем файлы в окне Spotify…"
                try await driver.prepare(urls, allowedTotals: previous...(previous + sent.count))
                if test {
                    try await driver.discardPreview(group.count)
                    continue
                }
                status = "Передаём в Spotify…"
                try await driver.send(group.count, allowedTotals: previous...(previous + sent.count + group.count)) {
                    try Task.checkCancellation()
                    var next = self.ledger
                    try next.beforePress(group, following:sent)
                    var hashes = next.preparedHashes ?? [:]
                    for (track,file) in zip(group,urls) { hashes[track.oid] = try Checkpoint.digest(file) }
                    next.preparedHashes = hashes
                    try self.persist(next)
                }
                sent += group.map(\.oid)
                files += urls
                didHandOff?(group.map(\.id))
                status = "Передано в Spotify — \(sent.count) из \(pending.count)."
            }
        }
        if test {
            guard try await driver.library() == previous else { throw Problem("Во время теста изменился счётчик Spotify.") }
            return
        }
        batch = "Проверяем импорт"
        let added = try await driver.settle(previous: previous, count: sent.count) { n in
            self.status = "В «Импортировано» — \(n) из \(sent.count). Ждём окончания обработки…"
        }
        try Task.checkCancellation()
        var confirmed = Set(pending.indices)
        if added != pending.count {
            confirmed = try await driver.visibleMatches(files)
            if confirmed.count > added { confirmed = [] }
        }
        try Task.checkCancellation()
        var next = ledger
        next.accepted(confirmed:Set(confirmed.map { pending[$0].oid }))
        try persist(next)
        received = Set(confirmed.map { pending[$0].id })
        unconfirmed = Set(pending.indices.filter { !confirmed.contains($0) }.map { pending[$0].id })
        complete = received.count
        finished = true
    }

    func start(test: Bool) {
        guard !busy, !blocked, test || (!tracks.isEmpty && !finished) else { return }
        busy = true
        batch = ""
        status = "Проверяем Spotify…"
        task = Task {
            defer { busy = false; task = nil }
            do {
                let driver = try SpotifyDriver()
                driver.focusChanged = { [weak state = self] waiting in
                    state?.status = waiting ? "Вернитесь в Spotify. Импорт продолжится автоматически." : "Сверяем файлы в окне Spotify…"
                }
                driver.beginImport()
                let fetcher = Fetcher()
                defer { fetcher.close() }
                let fm = FileManager.default
                let demos = (1...11).map {
                    Recording(id: String($0), title: "Тест \($0)", artist: "Origin", storage: "", oid: "", bytes: 0)
                }
                let pending = test ? demos : tracks.filter { !ledger.submitted.contains($0.oid) }
                if !test { locked = true }
                let batches = try fm.url(for:.cachesDirectory, in:.userDomainMask, appropriateFor:nil, create:true)
                    .appendingPathComponent("app.origin.spotifyimport/Batches", isDirectory:true)
                try fm.createDirectory(at:batches, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
                guard batches.resolvingSymlinksInPath().standardizedFileURL == batches.standardizedFileURL else {
                    throw Problem("Проверьте папку временных файлов Origin.")
                }
                try await run(pending,test:test,driver:driver,root:batches) { group, dir in
                    if !test { return try await fetcher.receiveBatch(group, in:dir) }
                    return try group.map { track in
                        try Task.checkCancellation()
                        let name = "Test-\(track.id).mp3"
                        guard let from = Bundle.main.resourceURL?.appendingPathComponent("Preview/\(name)") else { throw Problem("Нет демофайлов.") }
                        let to = dir.appendingPathComponent(name)
                        try fm.copyItem(at:from,to:to)
                        return to
                    }
                }
                batch = test ? "Проверка пройдена" : "Очередь завершена"
                status = test ? "Spotify показал две очереди, 10 и 1 файл. Обе закрыты без отправки."
                    : "Подтверждено в Spotify — \(complete). Проверьте остальные треки."
            } catch {
                if complete == 0 && ledger.uncertain.isEmpty { locked = false }
                blocked = !ledger.uncertain.isEmpty
                status = Task.isCancelled ? "Очередь остановлена." : error.localizedDescription
                if blocked { status += " Проверьте отправленные партии. Автоповтора не будет." }
                trusted = AXIsProcessTrusted()
            }
        }
    }
}
