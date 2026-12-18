import Foundation

// Only metadata from the source library enters the migration plan.
struct SourceSong: Identifiable {
  let ym: String?
  let title, artist: String
  var album: String? = nil
  var ms: Int? = nil
  var id: String { ym ?? "name:" + key + "|" + Self.norm(album ?? "") + "|" + String(ms ?? 0) }
  var key: String { Self.key(title, artist) }
  static func norm(_ s: String) -> String {
    s.lowercased().replacingOccurrences(of: "ё", with: "е").filter { $0.isLetter || $0.isNumber }
  }
  static func key(_ t: String, _ a: String) -> String { norm(t) + "|" + norm(a) }
  // Different editions and partial artist matches require a decision.
  func same(_ candidate: LikedSong) -> Bool {
    matches(
      key: Self.key(candidate.title, candidate.artist), album: candidate.album, ms: candidate.ms)
  }
  func matches(key candidate: String, album otherAlbum: String?, ms duration: Int?) -> Bool {
    guard key == candidate, !Self.norm(title).isEmpty,
      !Self.norm(artist).isEmpty
    else { return false }
    if let album, !album.isEmpty, let other = otherAlbum, !other.isEmpty,
      Self.norm(album) != Self.norm(other)
    {
      return false
    }
    if let ms, let other = duration, abs(ms - other) > 3500 { return false }
    return true
  }
  static func unique(_ input: [Self]) -> [Self] {
    var seen = Set<String>()
    return input.filter { seen.insert($0.id).inserted }
  }
}

struct VisibleSongs {
  private var groups = [String: [SourceSong]]()
  var count: Int { groups.count }
  mutating func add(_ songs: [SourceSong]) {
    for song in songs {
      let key = song.key
      if groups[key]?.contains(where: { $0.id == song.id }) != true {
        groups[key, default: []].append(song)
      }
    }
  }
  func contains(_ song: SourceSong) -> Bool {
    let key = song.key
    return groups[key]?.contains {
      song.matches(key: key, album: $0.album, ms: $0.ms)
    } == true
  }
}

struct SourceList {
  var songs: [SourceSong]
  var expected: Int?
  var label: String
  var skipped: Int = 0
  var summary: String {
    let n = songs.count
    let counts = expected.map { " — \(n) из \($0)" } ?? " — \(n). Список может быть неполным"
    return label + counts + (skipped > 0 ? ". Пропущено или повторяется — \(skipped)" : "")
  }
  // User-supplied links never determine the destination host, query, or request headers.
  static func endpoint(_ input: String) throws -> URL {
    let error = Problem("Вставьте ссылку на открытый плейлист Яндекс Музыки.")
    guard input.utf8.count <= 3000,
      let url = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme == "https",
      [
        "music.yandex.ru", "music.yandex.com", "music.yandex.by", "music.yandex.kz",
        "music.yandex.uz",
      ].contains(url.host?.lowercased() ?? ""),
      url.user == nil, url.password == nil, url.port == nil
    else { throw error }
    let parts = url.percentEncodedPath.split(separator: "/").map(String.init)
    var path: String
    if parts.count == 2, parts[0] == "playlists", let uuid = UUID(uuidString: parts[1]) {
      path = "/playlist/" + uuid.uuidString.lowercased()
    } else if parts.count == 4, parts[0] == "users", parts[2] == "playlists",
      parts[1].range(of: #"^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,99}$"#, options: .regularExpression)
        != nil,
      parts[3].range(of: #"^[0-9]{1,14}$"#, options: .regularExpression) != nil
    {
      path = "/" + parts.joined(separator: "/")
    } else {
      throw error
    }
    guard let endpoint = URL(string: "https://api.music.yandex.net" + path) else { throw error }
    return endpoint
  }

  static func fetch(_ text: String, send: SpotifyAPI.Transport = SpotifyAPI.live) async throws
    -> SourceList
  {
    let endpoint = try endpoint(text)
    var request = URLRequest(url: endpoint)
    request.timeoutInterval = 30
    let (data, status) = try await send(request)
    guard status == 200, data.count < 64 * 1024 * 1024 else {
      throw Problem(
        "Плейлист недоступен. Для закрытых лайков откройте «Мне нравится» в приложении и прочитайте окно."
      )
    }
    return try decode(data)
  }

  static func decode(_ data: Data) throws -> Self {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let result = root["result"] as? [String: Any], let tracks = result["tracks"] as? [Any],
      tracks.count <= 30000
    else {
      throw Problem("Яндекс Музыка не вернула список треков.")
    }
    let songs = tracks.compactMap { item -> SourceSong? in
      guard let entry = item as? [String: Any] else { return nil }
      let t = entry["track"] as? [String: Any] ?? entry
      let raw = t["id"] ?? entry["id"]
      let id = (raw as? String) ?? (raw as? NSNumber)?.stringValue
      let ym = id?.split(separator: ":").first.map(String.init)
      let artists =
        (t["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(
          separator: ", ") ?? ""
      let album = (t["albums"] as? [[String: Any]])?.first?["title"] as? String
      let name = t["title"] as? String ?? ""
      let version = t["version"] as? String ?? ""
      guard ym != nil || (!name.isEmpty && !artists.isEmpty) else { return nil }
      let duration = t["durationMs"] as? Int
      return SourceSong(
        ym: ym, title: name + (version.isEmpty ? "" : " (" + version + ")"), artist: artists,
        album: album,
        ms: duration.flatMap { (1...86_400_000).contains($0) ? $0 : nil })
    }
    let unique = SourceSong.unique(songs)
    guard !unique.isEmpty else { throw Problem("Нет доступных треков в плейлисте.") }
    return Self(
      songs: unique, expected: result["trackCount"] as? Int ?? tracks.count,
      label: result["title"] as? String ?? "Яндекс Музыка", skipped: tracks.count - unique.count)
  }
}

struct TransferRow: Identifiable {
  enum Choice: Hashable {
    case skip, archive
    case spotify(String)
  }
  let source: SourceSong
  let original: Recording?
  let exact: Bool
  var matches: [LikedSong] = []
  var choice: Choice = .skip
  var searched = false
  var saved = false
  var id: String { source.id }
  var title: String { source.title.isEmpty ? (original?.title ?? "Трек " + id) : source.title }
  var artist: String { source.artist.isEmpty ? (original?.artist ?? "") : source.artist }
  var spotifyID: String? {
    if case .spotify(let id) = choice, matches.contains(where: { $0.spotify == id }) { return id }
    return nil
  }
  var review: Bool { !saved && choice == .skip && (searched || original != nil) }
  var note: String {
    if choice == .archive {
      return exact ? "Замена по ID · файл Origin" : "Файл Origin · проверьте издание"
    }
    if saved { return "Уже в Spotify" }
    if let id = spotifyID, let track = matches.first(where: { $0.spotify == id }) {
      return "Spotify · " + (track.album ?? track.title)
    }
    if original != nil { return "Есть версия в Origin" }
    if searched { return matches.isEmpty ? "Не найдено" : "Проверьте версию" }
    return "Не проверено"
  }
  mutating func resolve(_ candidates: [LikedSong], existing: Set<String>, replace: Bool) {
    var seen = Set<String>()
    matches = candidates.filter { LikedSong.valid($0.spotify) && seen.insert($0.spotify).inserted }
    searched = true
    let close = matches.filter { source.same($0) }
    saved = close.contains { existing.contains($0.spotify) }
    if replace && exact {
      choice = .archive
    } else if !saved && close.count == 1 && (!replace || original == nil) {
      choice = .spotify(close[0].spotify)
    } else {
      choice = .skip
    }
  }
  static func plan(_ songs: [SourceSong], catalog: [Recording], replace: Bool) -> [Self] {
    let ids = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
    let names = Dictionary(grouping: catalog, by: { SourceSong.key($0.title, $0.artist) })
    return songs.map { song in
      let byID = song.ym.flatMap { ids[$0] }
      let namesake = names[song.key] ?? []
      let r = byID ?? (namesake.count == 1 ? namesake.first : nil)
      return Self(
        source: song, original: r, exact: byID != nil,
        choice: byID != nil && replace ? .archive : .skip)
    }
  }
  static func queue(_ rows: [Self]) -> [Recording] {
    var seen = Set<String>()
    return rows.compactMap { row in
      guard row.choice == .archive, let song = row.original, seen.insert(song.oid).inserted else {
        return nil
      }
      return song
    }
  }
  static func pending(_ rows: [Self], excluding: Set<String>) -> [String] {
    var seen = excluding
    return rows.compactMap { row in
      guard let id = row.spotifyID, LikedSong.valid(id), seen.insert(id).inserted else {
        return nil
      }
      return id
    }
  }
}
