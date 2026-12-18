import AppKit
import ApplicationServices

protocol MusicElement {
  var role: String { get }
  var text: String { get }
  var destination: URL? { get }
  var children: [Self] { get }
  func nextPage() -> Bool
}

extension Node: MusicElement {
  var destination: URL? { (attribute("AXURL") as? URL) ?? URL(string: string("AXURL")) }
  func nextPage() -> Bool {
    AXUIElementPerformAction(el, "AXScrollDownByPage" as CFString) == .success
  }
}

enum MusicClient: CaseIterable {
  case yandex, spotify
  var name: String { self == .yandex ? "Яндекс Музыка" : "Spotify" }
  var tab: String { self == .yandex ? "Мне нравится" : "Любимые треки" }
  private var ids: [String] {
    self == .spotify
      ? ["com.spotify.client"]
      : [
        "ru.yandex.desktop.music", "ru.yandex.music", "com.yandex.desktop.music",
        "com.yandex.music",
      ]
  }
  private var names: [String] {
    self == .spotify
      ? ["Spotify"] : ["Яндекс Музыка", "Яндекс.Музыка", "Yandex Music", "YandexMusic"]
  }
  var running: NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { app in
      (app.bundleIdentifier.map(ids.contains) == true
        || (names.contains(app.localizedName ?? "") && app.activationPolicy == .regular))
    }
  }
  var location: URL? {
    if let app = running?.bundleURL { return app }
    for id in ids {
      if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
    }
    for dir in FileManager.default.urls(
      for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
    {
      for n in names {
        let url = dir.appendingPathComponent(n + ".app")
        if FileManager.default.fileExists(atPath: url.path) { return url }
      }
    }
    return nil
  }
  var state: String {
    running != nil ? "Открыто" : (location == nil ? "Не найдено" : "Установлено")
  }
  func link(_ url: URL) -> (kind: String, id: String)? {
    if self == .spotify && url.scheme == "spotify" {
      let components = url.absoluteString.components(separatedBy: ":")
      guard components.count == 3, ["artist", "track", "album"].contains(components[1]),
        LikedSong.valid(components[2])
      else { return nil }
      return (components[1], components[2])
    }
    guard let host = url.host?.lowercased(),
      self == .spotify
        ? host == "open.spotify.com"
        : [
          "music.yandex.ru", "music.yandex.kz", "music.yandex.com", "music.yandex.by",
          "music.yandex.uz",
        ].contains(host)
    else { return nil }
    let parts = url.pathComponents
    guard parts.count >= 3, let kind = parts.dropLast().last,
      ["track", "artist", "album"].contains(kind),
      let id = parts.last,
      self == .spotify
        ? LikedSong.valid(id) : id.range(of: #"^[0-9]{1,16}$"#, options: .regularExpression) != nil
    else { return nil }
    return (kind, id)
  }

  // Only read accessible metadata from the music application, never other windows, files, or credentials.
  func visible(pid: pid_t, scroll: Bool) throws -> (songs: [SourceSong], scrolled: Bool) {
    guard AXIsProcessTrusted() else {
      throw Problem(
        "Для чтения окон разрешите Origin «Универсальный доступ». Можно использовать ссылку без этого разрешения."
      )
    }
    let app = Node(el: AXUIElementCreateApplication(pid))
    AXUIElementSetMessagingTimeout(app.el, 1)
    guard let window = app.list("AXWindows").first(where: { $0.role == "AXWindow" }) else {
      throw Problem("Откройте окно «\(name)» и раздел «\(tab)».")
    }
    return try extract(window, scroll: scroll)
  }
  private struct Part { let kind, id, text: String }
  func extract<Element: MusicElement>(_ window: Element, scroll: Bool) throws
    -> (songs: [SourceSong], scrolled: Bool)
  {
    var entries = [SourceSong]()
    var area: Element?
    var visited = 0
    func collect(_ node: Element, _ depth: Int) -> [Part] {
      if depth > 40 || visited >= 12000 || Task.isCancelled { return [] }
      visited += 1
      let role = node.role
      if ["AXTextField", "AXTextArea", "AXButton", "AXMenu", "AXToolbar"].contains(role) {
        return []
      }
      if role == "AXLink", let url = node.destination, let (kind, id) = link(url) {
        var text = node.text
        if text.isEmpty { text = node.children.first?.text ?? "" }
        return [Part(kind: kind, id: id, text: text)]
      }
      if role == "AXStaticText" {
        let t = node.text
        if t.range(of: #"^\d{1,3}:[0-5]\d$"#, options: .regularExpression) != nil {
          return [Part(kind: "duration", id: "", text: t)]
        }
        if !t.isEmpty && t.count < 300 && t.rangeOfCharacter(from: .letters) != nil {
          return [Part(kind: "title", id: "", text: t)]
        }
        return []
      }
      let before = entries.count
      let parts = node.children.flatMap { collect($0, depth + 1) }
      if scroll && role == "AXScrollArea" && area == nil && entries.count - before >= 2 {
        area = node
      }
      guard !parts.isEmpty else { return [] }
      let tracks = parts.filter { $0.kind == "track" }
      let durations = parts.filter { $0.kind == "duration" }
      let titles = parts.filter { $0.kind == "title" }
      let track =
        tracks.first(where: { !$0.text.isEmpty })
        ?? (tracks.isEmpty && durations.count == 1 && titles.count == 1 ? titles.first : nil)
      if Set(tracks.map(\.id)).count <= 1, let track, durations.count <= 1,
        parts.contains(where: { $0.kind == "artist" }),
        role == "AXRow" || role == "AXListItem" || durations.count == 1
      {
        var seen = Set<String>()
        let artist = parts.filter { $0.kind == "artist" && seen.insert($0.id).inserted }.map(\.text)
          .joined(separator: ", ")
        let seconds = parts.first(where: { $0.kind == "duration" })?.text.split(separator: ":")
          .compactMap { Int($0) }
        let ms = seconds.flatMap { $0.count == 2 ? ($0[0] * 60 + $0[1]) * 1000 : nil }
        if !artist.isEmpty {
          entries.append(
            SourceSong(
              ym: self == .yandex && !track.id.isEmpty ? track.id : nil, title: track.text,
              artist: artist, album: parts.first { $0.kind == "album" }?.text, ms: ms))
          return []
        }
      }
      return parts
    }
    _ = collect(window, 0)
    try Task.checkCancellation()
    guard !entries.isEmpty else {
      throw Problem(
        "\(name) не показывает ссылки на треки. Откройте «\(tab)» или используйте "
          + (self == .yandex ? "ссылку на плейлист." : "вход через Spotify."))
    }
    // A page action is addressed only to a scroll area containing multiple track rows.
    // Clients without it remain usable by scrolling manually. No keyboard or mouse events.
    let moved = area?.nextPage() ?? false
    return (SourceSong.unique(entries), moved)
  }
}
