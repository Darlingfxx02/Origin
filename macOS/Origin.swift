import ApplicationServices
import AppKit
import Combine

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
    var task: Task<Void, Never>?
    private(set) var ledger = Checkpoint()
    private var journal: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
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
        for folder in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) where folder.lastPathComponent.hasPrefix("Origin-") {
            try Task.checkCancellation()
            guard folder.resolvingSymlinksInPath().path == folder.path,
                  let files = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles),
                  let group = ledger.verifiedBatch(files, among: tracks) else { continue }
            if afterReset, try await driver.library() == 0 { return [] }
            let hits = try await driver.visibleMatches(group.map { $0.1 })
            if hits.isEmpty { continue }
            if afterReset {
                try ledger.beforePress(group.map { $0.0 })
                blocked = true
            }
            return group.indices.filter { hits.contains($0) }.map { group[$0].0 }
        }
        return []
    }

    func resolve(_ confirmed: [Recording] = []) {
        do {
            var verified = ledger
            verified.accepted(confirmed:Set(confirmed.map(\.oid)))
            try persist(verified)
            try reset(identity: nil)
            status = "Повторите сверку или вставьте код. Выберите только отсутствующие в Spotify треки."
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

    func start(test: Bool) {
        guard !busy, !blocked, test || (!tracks.isEmpty && !finished) else { return }
        busy = true
        batch = ""
        status = "Проверяем Spotify…"
        task = Task {
            defer {
                busy = false
                task = nil
            }
            do {
                let driver = try SpotifyDriver()
                let fetcher = Fetcher()
                defer { fetcher.close() }
                let fm = FileManager.default
                let demos = (1...11).map {
                    Recording(
                        id: String($0), title: "Тест \($0)", artist: "Origin", storage: "", oid: "", bytes: 0)
                }
                let pending = test ? demos : tracks.filter { !ledger.submitted.contains($0.oid) }
                if !test { locked = true }
                let plan = BatchPlan(pending)
                // Keep a private folder for this run. AppKit can reopen it for
                // later batches without navigating through the system picker.
                let batches = try fm.url(for: .cachesDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true).appendingPathComponent("app.origin.spotifyimport/Batches", isDirectory: true)
                try fm.createDirectory(at: batches, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard batches.resolvingSymlinksInPath().standardizedFileURL == batches.standardizedFileURL else {
                    throw Problem("Проверьте папку временных файлов Origin.")
                }
                let dir = batches.appendingPathComponent("Origin-" + UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer {
                    // Spotify may still be reading a batch after an ambiguous submit.
                    if test || ledger.uncertain.isEmpty { try? fm.removeItem(at: dir) }
                }
                var lastTotal: Int?
                for (idx, group) in plan.groups.enumerated() {
                    try Task.checkCancellation()
                    batch =
                        (test ? "Проверка" : "Партия") + " \(idx+1) из \(plan.groups.count) · \(group.count) шт."
                    status = "Проверяем «Добавленные файлы»…"
                    let before = try await driver.library()
                    if let lastTotal, before != lastTotal {
                        throw Problem("Медиатека изменилась. Проверьте раздел «Добавленные файлы».")
                    }
                    guard dir.resolvingSymlinksInPath().path == dir.path,
                          try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).isEmpty else {
                        throw Problem("Во временной папке появились другие файлы. Импорт остановлен.")
                    }
                    var urls = [URL]()
                    if test {
                        for track in group {
                            try Task.checkCancellation()
                            let name = "Test-\(track.id).mp3"
                            guard let from = Bundle.main.resourceURL?.appendingPathComponent("Preview/\(name)")
                            else { throw Problem("Нет демофайлов.") }
                            let to = dir.appendingPathComponent(name)
                            try fm.copyItem(at: from, to: to)
                            urls.append(to)
                        }
                    } else {
                        status = "Скачиваем и проверяем файлы…"
                        urls = try await fetcher.receiveBatch(group, in: dir)
                    }
                    status = "Сверяем файлы в окне Spotify…"
                    try await driver.prepare(urls, expectedTotal: before)
                    if test {
                        try await driver.discardPreview(group.count)
                        lastTotal = before
                    } else {
                        status = "Отправляем в Spotify…"
                        let added = try await driver.send(group.count, previous: before, progress: { n in
                            self.status = "Spotify добавил \(n) из \(group.count). Проверяем результат…"
                        }) {
                            try Task.checkCancellation()
                            var next = self.ledger
                            try next.beforePress(group)
                            next.preparedHashes = try Dictionary(uniqueKeysWithValues:
                                zip(group,urls).map { ($0.oid, try Checkpoint.digest($1)) })
                            try self.persist(next)
                        }
                        var confirmed = Set(group.indices)
                        if added != group.count {
                            confirmed = (try? await driver.visibleMatches(urls)) ?? []
                            if confirmed.count != added { confirmed = [] }
                        }
                        var next = ledger
                        next.accepted(confirmed: Set(confirmed.map { group[$0].oid }))
                        try persist(next)
                        received.formUnion(confirmed.map { group[$0].id })
                        unconfirmed.formUnion(group.indices.filter { !confirmed.contains($0) }.map { group[$0].id })
                        complete += confirmed.count
                        lastTotal = before + added
                    }
                    if idx + 1 < plan.groups.count {
                        for file in urls { try fm.removeItem(at: file) }
                    }
                }
                if test {
                    let after = try await driver.library()
                    guard after == lastTotal else { throw Problem("Во время теста изменился счётчик Spotify.") }
                } else {
                    finished = true
                }
                batch = test ? "Проверка пройдена" : "Очередь завершена"
                status =
                    test
                    ? "Spotify показал две очереди, 10 и 1 файл. Обе закрыты без отправки."
                    : "Передано в Spotify — \(complete). Проверьте результат в «Добавленных файлах»."
            } catch {
                if complete == 0 && ledger.uncertain.isEmpty { locked = false }
                blocked = !ledger.uncertain.isEmpty
                status =
                    Task.isCancelled
                    ? "Очередь остановлена. Закройте окно импорта в Spotify, если оно открыто."
                    : error.localizedDescription
                if blocked { status += " Последняя партия могла уйти в облако. Автоповтора не будет." }
                trusted = AXIsProcessTrusted()
            }
        }
    }
}
