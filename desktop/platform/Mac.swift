import AppKit
import ApplicationServices
import Combine
import Foundation

typealias Receiver = @convention(c) (UnsafePointer<CChar>) -> Void
private typealias Object = [String: Any]

// The Rust window owns the only UI. No token, audio, or filesystem path crosses this interface.
@MainActor private final class Adapter: NSObject {
    static let shared = Adapter()
    var callback: Receiver?
    private var work: Task<Void,Never>?
    private var api: SpotifyAPI?
    private let importer = ImportState()
    private var recovered = [Recording]()
    private var retry = [Recording]()
    private var readerID = ""
    private var observers = Set<AnyCancellable>()

    func emit(_ data: Object) {
        guard let bytes = try? JSONSerialization.data(withJSONObject: data) else { return }
        String(decoding: bytes, as: UTF8.self).withCString { callback?($0) }
    }
    func start(_ f: @escaping Receiver) {
        callback = f
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openQueue(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        importer.$status.dropFirst().sink { [weak self] text in
            self?.emit(["kind":"progress","text":text])
        }.store(in: &observers)
        importer.$complete.dropFirst().sink { [weak self] n in
            self?.emit(["kind":"count","n":n])
        }.store(in: &observers)
        importer.$batch.dropFirst().sink { [weak self] s in
            self?.emit(["kind":"batch","text":s])
        }.store(in: &observers)
        importer.didHandOff = { [weak self] ids in
            self?.emit(["kind":"processing","ids":ids])
        }
    }
    @objc func openQueue(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        if let code = e.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
            code.hasPrefix("origin-import://queue/"), code.utf8.count <= 4096 {
            emit(["kind":"code","text":code])
        }
    }
    func accept(_ line: String) {
        guard let args = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
              let cmd = args["cmd"] as? String else { return }
        if cmd == "cancel" { work?.cancel(); importer.task?.cancel(); return }
        guard work == nil else { return }
        work = Task {
            defer { work = nil; emit(["kind":"done"]) }
            do { try await perform(cmd,args) } catch {
                emit(["kind":"error", "text": Task.isCancelled ? "Остановлено" : error.localizedDescription])
            }
        }
    }
    private func song(_ s: LikedSong) -> Object {
        ["id":s.spotify,"title":s.title,"artist":s.artist,"album":s.album ?? "","ms":s.ms ?? 0]
    }
    private func source(_ s: SourceSong) -> Object {
        ["id":s.ym ?? "","title":s.title,"artist":s.artist,"album":s.album ?? "","ms":s.ms ?? 0]
    }
    private func perform(_ cmd: String,_ args: Object) async throws {
        let ids = args["ids"] as? [String] ?? []
        let identity = args["identity"] as? String ?? ""
        switch cmd {
        case "forget": try SpotifyAPI.forget(); api = nil; readerID = ""
        case "access", "detect":
            if cmd == "access" { importer.requestAccess() }
            emit(["kind":"devices","spotify":MusicClient.spotify.state,"yandex":MusicClient.yandex.state,
                    "yandexOpen":MusicClient.yandex.running != nil, "spotifyOpen":MusicClient.spotify.running != nil,
                    "trusted":AXIsProcessTrusted()])
        case "playlist":
            let list = try await SourceList.fetch(args["link"] as? String ?? "")
            try Task.checkCancellation()
            emit(["kind":"source","songs":list.songs.map(source),"expected":list.expected ?? list.songs.count])
        case "yandex", "spotify":
            let client: MusicClient = cmd == "yandex" ? .yandex : .spotify
            guard let app = client.running else { throw Problem("Откройте \(client.name) и раздел «\(client.tab)».") }
            let pid = app.processIdentifier
            let scroll = args["scroll"] as? Bool ?? false
            var seen = Set<String>(), stale = 0
            for _ in 0..<600 {
                guard !app.isTerminated else { break }
                let task = Task.detached { try client.visible(pid:pid,scroll:scroll) }
                let (songs,moved) = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
                try Task.checkCancellation()
                let added = songs.filter { seen.insert($0.id).inserted }
                stale = added.isEmpty ? stale + 1 : 0
                if !added.isEmpty { emit(["kind":cmd,"songs":added.map(source)]) }
                if moved && stale >= 3 { break }
                try await Task.sleep(nanoseconds:850_000_000)
            }
        case "login", "resume":
            guard let (reader,user) = try await SpotifyAPI.reader(interactive:cmd=="login",expected:identity) else { return }
            let uid = try user.identity
            if !identity.isEmpty && identity != uid { throw Problem("Войдите в тот же аккаунт Spotify.") }
            let songs = try await reader.liked { done, total in
                self.emit(["kind":"progress","text":"Spotify · \(done) из \(total) лайков"])
            }
            try Task.checkCancellation()
            api = reader
            readerID = uid
            emit(["kind":"library","account":user.display_name ?? "Spotify","identity":uid,
                  "songs":songs.map(song)])
        case "search":
            guard let reader = api, readerID == identity, let queries = args["queries"] as? [Object]
            else { throw Problem("Повторите вход в Spotify.") }
            for q in queries {
                try Task.checkCancellation()
                let hits = try await reader.search(title:q["title"] as? String ?? "",artist:q["artist"] as? String ?? "")
                emit(["kind":"result","index":q["index"] as? Int ?? -1,"songs":hits.map(song)])
                try await Task.sleep(nanoseconds:155_000_000)
            }
        case "save", "remove", "restore":
            guard !identity.isEmpty, readerID == identity else { throw Problem("Повторите сверку в Spotify.") }
            let edit = try await SpotifyAPI.signIn(edit:true)
            try await edit.update(ids,for:identity,restore:cmd != "remove",afterVerification:cmd == "save") { batch in
                self.emit(["kind":"receipt","ids":batch])
            }
        case "resolve":
            guard importer.blocked else { throw Problem("Сначала проверьте очередь.") }
            let driver = try SpotifyDriver()
            let latest = try await driver.completeSnapshot(includeLocal:true)
            guard latest.processing.isEmpty else { throw Problem("Дождитесь окончания обработки в Spotify.") }
            let refreshed = try await importer.recoverCachedBatch(importer.tracks,using:driver)
            guard latest.retryCandidates(retry).count == retry.count,
                  Set(refreshed.map(\.oid)) == Set(recovered.map(\.oid)) else {
                recovered = refreshed
                retry = latest.retryCandidates(retry)
                let pending = Set(importer.ledger.uncertain).subtracting(refreshed.map(\.oid))
                let names = importer.tracks.filter { pending.contains($0.oid) }.map(\.title)
                emit(["kind":"blocked","found":recovered.count,"remaining":pending.count,"retry":retry.map(\.id),"text":names.joined(separator:", ")])
                throw Problem("Статус изменился. Проверьте обновлённый список.")
            }
            importer.resolve(recovered, retry:retry)
            if importer.blocked { throw Problem(importer.status) }
            emit(["kind":"resolved","ids":recovered.map(\.id)])
            recovered = []
            retry = []
        case "import", "test":
            let test = cmd == "test"
            guard identity.isEmpty || identity == readerID else { throw Problem("Сначала сверьте аккаунт Spotify.") }
            recovered = []
            retry = []
            try importer.reset(identity:identity.isEmpty ? nil : identity)
            if !test {
                guard let url = Bundle.main.url(forResource:"replacements",withExtension:"json") else { throw Problem("Каталог недоступен.") }
                let rows = try JSONDecoder().decode(LibraryIndex.self,from:Data(contentsOf:url)).rows
                let lookup = Dictionary(uniqueKeysWithValues:rows.map{($0.id,$0)})
                var prior = Set(importer.ledger.submitted)
                var seen = Set<String>()
                let tracks = ids.compactMap { lookup[$0] }
                guard !ids.isEmpty && tracks.count == ids.count && tracks.allSatisfy({seen.insert($0.oid).inserted})
                else { throw Problem("Проверьте состав очереди.") }
                emit(["kind":"progress","text":"Сверяем очередь с разделом «Импортировано» в Spotify…"])
                let driver = try SpotifyDriver()
                let state = try await driver.completeSnapshot(includeLocal: !prior.isEmpty)
                guard state.processing.isEmpty else { throw Problem("Spotify ещё обрабатывает файлы. Дождитесь завершения импорта.") }
                if !prior.isEmpty, !identity.isEmpty {
                    retry = importer.reviewFailures(tracks, snapshot:state)
                    prior.subtract(retry.map(\.oid))
                }
                // Treat matches as skips for this run only. Never offer to
                // remove a like for them, or write guesses to the journal.
                let uncertain = Set(importer.ledger.uncertain)
                let hadJournal = !prior.isEmpty
                prior.formUnion(state.existing(in:rows).subtracting(uncertain))
                importer.tracks = tracks.filter { !prior.contains($0.oid) }
                if !importer.blocked && !hadJournal && !identity.isEmpty {
                    recovered = try await importer.recoverCachedBatch(importer.tracks, using: driver, afterReset: true)
                }
                emit(["kind":"skipped","ids":tracks.filter {prior.contains($0.oid)}.map(\.id)])
            }
            if !importer.blocked && (test || !importer.tracks.isEmpty) {
                try Task.checkCancellation()
                importer.start(test:test)
                await importer.task?.value
            }
            if !test {
                emit(["kind":"received","ids":Array(importer.received)])
                emit(["kind":"unconfirmed","ids":Array(importer.unconfirmed)])
            }
            if importer.blocked {
                if !test, recovered.isEmpty, !Task.isCancelled, let driver = try? SpotifyDriver() {
                    recovered = (try? await importer.recoverCachedBatch(importer.tracks,using:driver)) ?? []
                }
                let pending = Set(importer.ledger.uncertain).subtracting(recovered.map(\.oid))
                let names = importer.tracks.filter { pending.contains($0.oid) }.map(\.title)
                emit(["kind":"blocked","found":recovered.count,"remaining":pending.count,"retry":retry.map(\.id),"text":names.joined(separator:", ")])
                throw Problem("Проверьте отправленные треки в Spotify. Автоматического повтора не будет.")
            }
            if !importer.tracks.isEmpty && !importer.finished || test && importer.batch != "Проверка пройдена" {
                throw Problem(importer.status)
            }
        default: throw Problem("Неизвестная команда.")
        }
    }
}

@_cdecl("origin_start")
@MainActor public func originStart(_ f: @escaping @convention(c) (UnsafePointer<CChar>) -> Void) {
    Adapter.shared.start(f)
}
@_cdecl("origin_send")
@MainActor public func originSend(_ ptr: UnsafePointer<CChar>) {
    Adapter.shared.accept(String(cString:ptr))
}
