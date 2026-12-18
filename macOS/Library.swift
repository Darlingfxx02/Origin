import CryptoKit
import Foundation
import JavaScriptCore

struct LikedSong: Codable {
  let artist, title, spotify: String
  let album: String?
  let ms: Int?
  static func valid(_ value: String) -> Bool {
    value.utf8.count == 22
      && value.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
      }
  }
}

struct Candidate: Identifiable {
  var id: String { recording.id }
  let recording: Recording
  let original: LikedSong
  let check: Bool
  let reason: String
  static func match(_ songs: [LikedSong], resources: URL) throws -> [Candidate] {
    struct Hit: Decodable {
      let id, old, reason: String
      let check: Bool
    }
    let library = try Data(contentsOf: resources.appendingPathComponent("replacements.json"))
    let rows = try JSONDecoder().decode(LibraryIndex.self, from: library).rows
    let matcher = try String(
      contentsOf: resources.appendingPathComponent("matcher.js"), encoding: .utf8)
    let input = try JSONEncoder().encode(songs)
    let failure = Problem("Не удалось сверить треки с каталогом Origin.")
    guard let context = JSContext() else { throw failure }
    context.evaluateScript(matcher)
    guard context.exception == nil,
      let value = context.objectForKeyedSubscript("originCompare")?.call(withArguments: [
        String(decoding: input, as: UTF8.self), String(decoding: library, as: UTF8.self),
      ]), context.exception == nil, value.isString, let result = value.toString()
    else { throw failure }
    let hits = try JSONDecoder().decode([Hit].self, from: Data(result.utf8))
    let likes = Dictionary(songs.map { ($0.spotify, $0) }, uniquingKeysWith: { first, _ in first })
    let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    return try hits.sorted { !$0.check && $1.check }.compactMap { hit in
      guard let track = byID[hit.id], let song = likes[hit.old] else { throw failure }
      guard seen.insert(track.oid).inserted else { return nil }
      return Candidate(recording: track, original: song, check: hit.check, reason: hit.reason)
    }
  }
  // Only the current scan can supply Spotify IDs. A pasted queue or a prior upload never qualifies.
  static func eligible(_ scan: [Candidate], received: Set<String>, checked: Set<String>)
    -> [Candidate]
  {
    scan.filter {
      !$0.check && received.contains($0.id) && checked.contains($0.id)
        && LikedSong.valid($0.original.spotify)
    }
  }
}

struct ListenerProfile: Decodable {
  let account_id, id, display_name: String?
  var identity: String {
    get throws {
      guard let uid = account_id ?? id, !uid.isEmpty else {
        throw Problem("Spotify не указал аккаунт.")
      }
      return SHA256.hash(data: Data(uid.utf8)).map { String(format: "%02x", $0) }.joined()
    }
  }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

struct SpotifyAPI {
  typealias Transport = (URLRequest) async throws -> (Data, Int)
  private let token: String
  private let edit: Bool
  private let send: Transport

  static func live(_ request: URLRequest) async throws -> (Data, Int) {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 45
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request, delegate: NoRedirect())
    guard response.url == request.url, let http = response as? HTTPURLResponse else {
      throw Problem("Неожиданный ответ Spotify.")
    }
    return (data, http.statusCode)
  }
  @MainActor static func signIn(edit: Bool) async throws -> SpotifyAPI {
    guard let url = Bundle.main.url(forResource: "client", withExtension: "txt") else {
      throw Problem("В этой сборке вход через Spotify недоступен.")
    }
    let attempt = LoginAttempt(client: try String(contentsOf: url, encoding: .utf8), edit: edit)
    let (code, redirect) = try await BrowserLogin(attempt).run()
    return try await exchange(attempt, code: code, redirect: redirect, send: live)
  }
  static func exchange(
    _ attempt: LoginAttempt, code: String, redirect: String,
    send: @escaping Transport
  ) async throws -> SpotifyAPI {
    struct Grant: Decodable { let access_token, token_type, scope: String }
    var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    let fields = [
      "code": code, "redirect_uri": redirect, "grant_type": "authorization_code",
      "client_id": attempt.client, "code_verifier": attempt.verifier,
    ]
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~"))
    request.httpBody = Data(
      fields.map { k, v in k + "=" + (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
      }
      .joined(separator: "&").utf8)
    let (data, status) = try await send(request)
    guard status == 200, let grant = try? JSONDecoder().decode(Grant.self, from: data),
      grant.token_type.lowercased() == "bearer", !grant.access_token.isEmpty,
      Set(attempt.scope.split(separator: " ")).isSubset(of: Set(grant.scope.split(separator: " ")))
    else {
      throw Problem("Не удалось получить запрошенный доступ Spotify. Повторите вход.")
    }
    return SpotifyAPI(token: grant.access_token, edit: attempt.edit, send: send)
  }
  private func request(_ path: String, _ query: [URLQueryItem] = [], method: String = "GET")
    async throws -> Data
  {
    try Task.checkCancellation()
    let endpoint = path == "/search" ? path : "/me" + path
    var parts = URLComponents(string: "https://api.spotify.com/v1" + endpoint)!
    if !query.isEmpty { parts.queryItems = query }
    var req = URLRequest(url: parts.url!)
    req.httpMethod = method
    req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    let (data, status) = try await send(req)
    switch status {
    case 200...299: return data
    case 401: throw Problem("Срок входа истёк. Повторите вход в Spotify.")
    case 403:
      throw Problem("Spotify отказал в доступе. Проверьте права и список приглашённых в Origin.")
    case 429: throw Problem("Spotify временно ограничил запросы. Повторите попытку позже.")
    default: throw Problem("Ошибка Spotify (\(status)).")
    }
  }
  func profile() async throws -> ListenerProfile {
    try JSONDecoder().decode(ListenerProfile.self, from: await request(""))
  }
  func search(title: String, artist: String) async throws -> [LikedSong] {
    struct Name: Decodable { let name: String? }
    struct Track: Decodable {
      let id, uri, name: String?
      let artists: [Name]?
      let album, linked_from: Name?
      let duration_ms: Int?
      let is_local, is_playable: Bool?
    }
    struct Results: Decodable { let items: [Track?] }
    struct Page: Decodable { let tracks: Results }
    let q = String((title + " " + artist).prefix(180))
    let data = try await request(
      "/search",
      [
        .init(name: "q", value: q), .init(name: "type", value: "track"),
        .init(name: "limit", value: "10"),
      ])
    return try JSONDecoder().decode(Page.self, from: data).tracks.items.compactMap { t in
      guard let t, let id = t.id, LikedSong.valid(id), t.uri == "spotify:track:" + id,
        t.is_local != true, t.is_playable != false, t.linked_from == nil,
        let name = t.name, let artists = t.artists?.compactMap(\.name), !artists.isEmpty
      else { return nil }
      return LikedSong(
        artist: artists.joined(separator: ", "), title: name, spotify: id, album: t.album?.name,
        ms: t.duration_ms)
    }
  }
  func liked(progress: (Int, Int) async -> Void) async throws -> [LikedSong] {
    struct Name: Decodable { let name: String? }
    struct Track: Decodable {
      let id, uri, name: String?
      let artists: [Name]?
      let album, linked_from: Name?
      let duration_ms: Int?
      let is_local: Bool?
    }
    struct Item: Decodable { let track: Track? }
    struct Page: Decodable {
      let total: Int
      let items: [Item]
      let next: String?
    }
    var offset = 0
    var songs = [LikedSong]()
    var seen = Set<String>()
    while true {
      let data = try await request(
        "/tracks",
        [.init(name: "limit", value: "50"), .init(name: "offset", value: String(offset))])
      let page = try JSONDecoder().decode(Page.self, from: data)
      for item in page.items {
        guard let track = item.track, track.is_local != true, track.linked_from == nil,
          let id = track.id, LikedSong.valid(id), track.uri == "spotify:track:" + id,
          let name = track.name, !name.isEmpty, let artists = track.artists?.compactMap(\.name),
          !artists.isEmpty, seen.insert(id).inserted
        else { continue }
        songs.append(
          .init(
            artist: artists.joined(separator: ", "), title: name, spotify: id,
            album: track.album?.name, ms: track.duration_ms))
      }
      offset += page.items.count
      await progress(offset, page.total)
      if page.next == nil { break }
      guard !page.items.isEmpty, offset < page.total else {
        throw Problem("Неполный ответ Spotify. Повторите сверку.")
      }
    }
    return songs
  }
  private func uris(_ ids: [String]) -> [URLQueryItem] {
    [.init(name: "uris", value: ids.map { "spotify:track:" + $0 }.joined(separator: ","))]
  }
  private func saved(_ ids: [String]) async throws -> [Bool] {
    let data = try await request("/library/contains", uris(ids))
    let flags = try JSONDecoder().decode([Bool].self, from: data)
    guard flags.count == ids.count else { throw Problem("Spotify не подтвердил состояние лайков.") }
    return flags
  }
  // Undo logs need the write receipt even when the subsequent read fails.
  // Migration advances only after the whole block is confirmed, including previous likes.
  func update(
    _ ids: [String], for identity: String, restore: Bool, afterVerification: Bool = false,
    receipt: ([String]) async -> Void
  ) async throws {
    guard edit, !ids.isEmpty, ids.allSatisfy(LikedSong.valid), Set(ids).count == ids.count else {
      throw Problem("Список лайков для изменения не прошёл проверку.")
    }
    guard try await profile().identity == identity else {
      throw Problem("Вы вошли в другой аккаунт Spotify. Лайки не изменены.")
    }
    for start in stride(from: 0, to: ids.count, by: 40) {
      let group = Array(ids[start..<min(start + 40, ids.count)])
      let before = try await saved(group)
      let pending = zip(group, before).compactMap { $1 == restore ? nil : $0 }
      if !pending.isEmpty {
        _ = try await request("/library", uris(pending), method: restore ? "PUT" : "DELETE")
        if !afterVerification { await receipt(pending) }
        let after = try await saved(pending)
        guard after.allSatisfy({ $0 == restore }) else {
          throw Problem("Spotify пока не подтвердил изменения. Проверьте лайки.")
        }
      }
      if afterVerification { await receipt(group) }
    }
  }
}
