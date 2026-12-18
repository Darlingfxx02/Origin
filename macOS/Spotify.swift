import AppKit
import ApplicationServices
import AVFoundation

// Settle the whole run once, after all file pickers have closed.
struct ImportProgress {
    let before, expected: Int
    private var last: Int?
    private var since = 0.0
    private var stable = 0
    init(previous: Int, count: Int) { before = previous; expected = count }
    mutating func observe(_ total: Int?, busy: Bool, now: Double) throws -> Int? {
        guard let total, !busy else { stable = 0; last = nil; return nil }
        let delta = total - before
        guard delta >= 0, delta <= expected else { throw Problem("Во время отправки изменился список файлов Spotify.") }
        if total != last { since = now; stable = 0; last = total }
        stable += 1
        guard stable >= 3 else { return nil }
        if delta == expected || delta > 0 && now - since >= 30 { return delta }
        if delta == 0 && now - since >= 90 { throw Problem("Spotify не добавил ни одного файла. Проверьте раздел «Добавленные файлы».") }
        return nil
    }
}

// Spotify may show an ID3 title (different from the catalog) or the filename.
// Only accept an unambiguous title + duration from one visible track row.
struct ImportLabel {
    let title: String
    let seconds: Int

    static func read(_ file: URL) async throws -> Self {
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, (0...86400).contains(duration) else { throw Problem("Неизвестная длительность") }
        let fields = try await asset.load(.commonMetadata)
        let name = AVMetadataItem.metadataItems(from: fields, filteredByIdentifier: .commonIdentifierTitle).first
        var title = try await name?.load(.stringValue)
        // AVFoundation can expose a FLAC title only as a Vorbis comment.
        // Spotify displays that tag instead of the prepared filename.
        if title?.isEmpty != false, file.pathExtension.lowercased() == "flac" {
            for format in try await asset.load(.availableMetadataFormats) {
                let metadata = try await asset.loadMetadata(for:format)
                if let tag = metadata.first(where:{ $0.identifier?.rawValue.lowercased() == "vorb/title" }),
                   let value = try await tag.load(.stringValue), !normalized(value).isEmpty {
                    title = value
                    break
                }
            }
        }
        return Self(title: normalized(title ?? file.deletingPathExtension().lastPathComponent), seconds: Int(duration))
    }
    static func key(_ value: String) -> String {
        normalized(value.replacingOccurrences(of: "\u{feff}", with: "")).lowercased()
    }
    static func length(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]),
              (0...1440).contains(m), (0...59).contains(s) else { return nil }
        return m*60 + s
    }
    // The playing row can have an empty index cell. Other rows may
    // omit their album. Never infer the title column from row length.
    static func titleIndex(_ row: [String]) -> Int {
        row.count >= 3 && (row[0].isEmpty || Int(row[0]) != nil) ? 1 : 0
    }
    func matches(_ row: [String]) -> Bool {
        guard !title.isEmpty, seconds > 0, let last = row.last, let duration = Self.length(last),
              abs(duration - seconds) <= 1 else { return false }
        return Self.key(row[Self.titleIndex(row)]) == Self.key(title)
    }
    static func catalog(_ track: Recording) -> Self {
        Self(title: normalized(track.title), seconds: (track.durationMs ?? -100_000) / 1000)
    }
    static func confirmed(_ labels: [Self], rows: [[String]]) -> Set<Int> {
        let byTitle = Dictionary(grouping: labels.indices, by: { key(labels[$0].title) })
        var ids = Set<Int>()
        for row in rows {
            guard row.count > 1, let candidates = byTitle[key(row[titleIndex(row)])] else { continue }
            let hits = candidates.filter { labels[$0].matches(row) }
            if hits.count == 1, let hit = hits.first { ids.insert(hit) }
        }
        return ids
    }
}

func normalized(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

// A freshly opened Spotify page may render the column headers before its tracks.
struct ImportBaseline {
    private var emptySince: Double?

    mutating func observe(_ count: Int?, now: Double) -> Int? {
        guard count == 0 else { emptySince = nil; return count }
        guard let since = emptySince else { emptySince = now; return nil }
        return now - since >= 1.2 ? 0 : nil
    }
}

enum SpotifyUI {
    static func total(_ labels: [String], emptyTable: @autoclosure () -> Bool = false) -> Int? {
        var quota = false
        for i in labels.indices {
            let value = labels[i].lowercased()
            guard value.contains("часов импорта") || value.contains("import hours") ||
                  value.contains("hours of import") || value.contains("час") && value.contains("импорт") else { continue }
            quota = true
            for offset in 0...min(3,i) {
                let part = normalized(labels[i-offset])
                if part.range(of: #"^[\d ]+ (объект[а-я]*|трек[а-я]*|файл[а-я]*|items?|files?|tracks?)\b"#, options: [.regularExpression,.caseInsensitive]) != nil {
                    return Int(part.prefix(while: { $0.isNumber || $0 == " " }).filter(\.isNumber))
                }
            }
        }
        // Spotify omits the item count for an empty library. The hours quota
        // can also read 0/100 with dozens of tracks, so it never proves zero.
        guard quota, emptyTable(), !labels.contains(where: {
            $0.range(of: #"загрузка|загружается|обработка|обрабатывается|не удалось загрузить|ошибка импорта|loading|processing|failed to load|import failed"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
        }) else { return nil }
        return 0
    }
    static func selectionIsExact(_ rows: [URL], _ expected: [URL]) -> Bool {
        func paths(_ list: [URL]) -> Set<String> {
            Set(list.filter(\.isFileURL).map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        }
        let wanted = paths(expected)
        return (1...BatchPlan.limit).contains(expected.count) && rows.count == expected.count &&
            wanted.count == expected.count && paths(rows) == wanted
    }
    static func canContinue(_ texts: [String]) -> Bool {
        let lines = Set(texts.map(normalized))
        return !lines.isDisjoint(with: ["Импортировать","Import"]) &&
            lines.isDisjoint(with: ["Импорт в медиатеку","Import to Your Library","Import to Library","Выбрать файлы","Select files","Select Files"])
    }
    static func matchesReview(_ texts: [String], count: Int) -> Bool {
        let lines = Set(texts.map(normalized))
        guard (1...BatchPlan.limit).contains(count),
              !lines.isDisjoint(with: ["Импорт в медиатеку","Import to Your Library","Import to Library"]),
              !lines.isDisjoint(with: ["Импортировать", "Import"]) else { return false }
        let counters = lines.filter { $0.range(of: #"^\d+ (из|of) \d+$"#, options: .regularExpression) != nil }
        return counters.count == 1 && (counters.contains("1 из \(count)") || counters.contains("1 of \(count)"))
    }
}

// The summary above the list includes failed imports from "Only on this device".
// Use the Imported table for receipts. Ignore pending rows even during recovery.
struct CloudSnapshot {
    let count: Int
    // An error may still be in the Imported table while Spotify moves it.
    private(set) var importedFailures = 0
    var successfulCount: Int { count - importedFailures }
    // While retrying a device-only file Spotify can show both the old error
    // and the new upload in Imported. A local error outside that table must
    // never excuse an unrelated change to the library.
    func transferCount(in allowed: ClosedRange<Int>) throws -> Int {
        guard allowed.contains(successfulCount) else {
            throw Problem("Во время отправки изменился список файлов Spotify.")
        }
        return successfulCount
    }
    var completed = [[String]]()
    var processing = [[String]]()
    var failed = [[String]]()

    // Imported files often show the uploader in place of the artist. Never
    // infer a recording solely from a common title or from an album cell.
    func existing(in catalog: [Recording]) -> Set<String> {
        let byTitle = Dictionary(grouping: catalog, by: { ImportLabel.key($0.title) })
        var matches = Set<String>()
        for row in completed {
            guard row.count >= 4, let last = row.last, let seconds = ImportLabel.length(last) else { continue }
            let i = ImportLabel.titleIndex(row)
            let title = ImportLabel.key(row[i]), artist = ImportLabel.key(row[i+1])
            let album = row.count >= i+5 ? ImportLabel.key(row[i+2]) : ""
            guard !title.isEmpty, let candidates = byTitle[title] else { continue }
            let hits = Set(candidates.compactMap { track -> String? in
                guard let ms = track.durationMs, ms > 0, abs(ms/1000 - seconds) <= 1 else { return nil }
                let expected = ImportLabel.key(track.album ?? "")
                if !expected.isEmpty && !album.isEmpty && expected != album { return nil }
                guard !album.isEmpty && album == expected || !artist.isEmpty && artist == ImportLabel.key(track.artist) else { return nil }
                return track.oid
            })
            if hits.count == 1, let oid = hits.first { matches.insert(oid) }
        }
        return matches
    }

    static func isError(_ text: String) -> Bool {
        text.range(of: #"ошибка импорта|не удалось импортировать|сбой импорта|не удалось загрузить|import failed|upload failed|couldn.t import|import error"#, options: [.regularExpression,.caseInsensitive]) != nil
    }
    static func isBusy(_ text: String) -> Bool {
        text.range(of: #"^(загружаем|загружается|ид[её]т загрузка|обрабатывается|обработка|processing|uploading|waiting to upload|в очереди)(?:\s|[.…]|$)"#, options: [.regularExpression,.caseInsensitive]) != nil
    }
    mutating func add(_ cells: [String], imported: Bool, progress: Bool) {
        if cells.contains(where: Self.isError) {
            if imported { importedFailures += 1 }
            failed.append(cells)
            return
        }
        guard imported else { return }
        if progress || cells.contains(where: Self.isBusy) { processing.append(cells) }
        else { completed.append(cells) }
    }
    func retryCandidates(_ tracks: [Recording]) -> [Recording] {
        let names = tracks.map(ImportLabel.catalog)
        let problems = ImportLabel.confirmed(names, rows: failed)
        return tracks.indices.filter { i in
            problems.contains(i) && !(completed + processing).contains(where: names[i].matches)
        }.map { tracks[$0] }
    }
}

struct ImportStillProcessing: LocalizedError {
    var errorDescription: String? { "Spotify ещё обрабатывает файлы. Дождитесь завершения импорта." }
}

// Spotify mounts only part of a long grid. AXARIARowIndex includes the
// header at index 1. Never interpret an unmounted row as an absent track.
struct ImportPages {
    let total: Int
    private(set) var rows = [Int:[String]]()
    init(total: Int) { self.total = total }
    mutating func record(index: Int, cells: [String], progress: Bool) throws {
        guard index >= 2 && index - 1 <= total else { throw Problem("Список Spotify изменился. Повторите сверку.") }
        guard !progress && !cells.contains(where: CloudSnapshot.isBusy) else {
            throw ImportStillProcessing()
        }
        guard !cells.isEmpty, cells.contains(where: CloudSnapshot.isError) || cells.last.flatMap(ImportLabel.length) != nil
        else { return }
        rows[index] = cells
    }
    func result() throws -> CloudSnapshot {
        guard rows.count == total else { throw Problem("Не удалось прочитать все строки «Импортировано». Повторите сверку.") }
        var state = CloudSnapshot(count:total)
        for i in rows.keys.sorted() { state.add(rows[i]!,imported:true,progress:false) }
        return state
    }
}

struct Node {
    let el: AXUIElement
    func element(_ key: String) -> Node? {
        guard let value = attribute(key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return Node(el: value as! AXUIElement)
    }
    var owner: pid_t? {
        var value: pid_t = 0
        return AXUIElementGetPid(el, &value) == .success ? value : nil
    }
    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }
    func string(_ name: String) -> String { (attribute(name) as? String) ?? "" }
    var role: String { string("AXRole") }
    var identifier: String { string("AXIdentifier") }
    var text: String {
        for field in ["AXTitle","AXDescription","AXValue","AXHelp"] {
            let value = normalized(string(field))
            if !value.isEmpty { return value }
        }
        return ""
    }
    func list(_ name: String) -> [Node] { (attribute(name) as? [AXUIElement] ?? []).map(Node.init) }
    var children: [Node] { list("AXChildren") }
    var enabled: Bool { attribute("AXEnabled") as? Bool != false }
    var file: URL? {
        if let url = attribute("AXURL") as? URL { return url }
        let s = string("AXURL")
        return s.hasPrefix("file:") ? URL(string: s) : nil
    }
    func set(_ key: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(el,key as CFString,value) == .success
    }
    func press() throws {
        try Task.checkCancellation()
        let label = text
        guard !label.isEmpty else { throw Problem("Окно Spotify изменилось перед нажатием. Проверьте очередь.") }
        guard enabled else { throw Problem("Кнопка «\(label)» сейчас недоступна.") }
        let result = AXUIElementPerformAction(el, "AXPress" as CFString)
        // A closing dialog can destroy its AX button before the reply arrives.
        // Callers verify the next window state instead of repeating the press.
        guard result == .success || result == .cannotComplete || result == .invalidUIElement || role.isEmpty
        else { throw Problem("Spotify не принял нажатие «\(label)».") }
    }
    func walk(skipRows: Bool = false, skipFileLists: Bool = false, limit: Int = 2400, match: (Node) -> Bool) -> Node? {
        var stack = [self], left = limit
        while let item = stack.popLast(), left > 0, !Task.isCancelled {
            left -= 1
            if match(item) { return item }
            if skipFileLists && ["AXOutline","AXTable","AXList","AXBrowser","AXGrid"].contains(item.role) { continue }
            if skipRows && item.role == "AXRow" { continue }
            stack.append(contentsOf: item.children.reversed())
        }
        return nil
    }
    func button(_ labels: [String]) -> Node? {
        walk(skipRows: true) { $0.role == "AXButton" && labels.contains($0.text) && $0.enabled }
    }
    // A previous folder can contain thousands of files. Never enumerate its rows to find controls.
    func named(_ name: String) -> Node? { walk(skipFileLists: true) { $0.identifier == name } }
    func audioURL() -> URL? { walk(limit: 35) { $0.file != nil }?.file }
    func importCells() -> ([String], Bool) {
        var cells = [String](), active = false
        _ = walk(limit:90) { item in
            if item.role == "AXProgressIndicator" { active = true }
            if item.role == "AXStaticText" { cells.append(item.text) }
            return false
        }
        // Preserve the empty number column in a playing row so that a
        // numeric song title cannot be mistaken for the track number.
        if let first = cells.first, Int(first) != nil,
           let column = children.first, column.role == "AXCell",
           column.walk(limit:20, match:{ $0.role == "AXStaticText" }) == nil {
            cells.insert("", at:0)
        }
        return (cells,active)
    }
    // macOS may add a non-file grouping row (for example "Today") to AXRows.
    func labels(skipRows: Bool = false) -> [String] {
        var result = [String]()
        _ = walk(skipRows: skipRows) { node in
            if ["AXStaticText","AXHeading","AXButton","AXGroup","AXRow","AXProgressIndicator","AXDialog"].contains(node.role) {
                let text = node.text
                if !text.isEmpty { result.append(text) }
            }
            return false
        }
        return result
    }
}

final class SpotifyDriver {
    var focusChanged: (@MainActor (Bool) -> Void)?
    private var lastDirectory: URL?
    private var settledRows: [[String]]?
    private let app: Node
    private let process: NSRunningApplication
    private let importButtons = ["Импортировать", "Import"]
    private let selectButtons = ["Выбрать файлы", "Select files", "Select Files"]
    private let pageNames = ["Добавленные файлы", "Local Files", "Added Files"]
    private let pid: pid_t

    init() throws {
        guard AXIsProcessTrusted() else {
            throw Problem("Разрешите Origin управлять интерфейсом Mac в разделе «Универсальный доступ», затем повторите.")
        }
        let clients = NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client")
        guard clients.count == 1, let spotify = clients.first else {
            throw Problem("Откройте Spotify на Mac и войдите в аккаунт.")
        }
        process = spotify
        pid = spotify.processIdentifier
        app = Node(el: AXUIElementCreateApplication(pid))
        AXUIElementSetMessagingTimeout(app.el, 2)
    }

    private func ready() throws {
        try Task.checkCancellation()
        if process.isTerminated || !AXIsProcessTrusted() { throw Problem("Нет доступа к окну Spotify.") }
    }
    private var windows: [Node] {
        var result = app.list("AXWindows")
        for key in ["AXMainWindow", "AXFocusedWindow"] {
            if let value = app.attribute(key), CFGetTypeID(value) == AXUIElementGetTypeID(),
               !result.contains(where: { CFEqual($0.el, value) }) {
                result.append(Node(el: value as! AXUIElement))
            }
        }
        return result
    }
    private var window: Node? {
        let all = windows.filter { $0.role == "AXWindow" }
        return all.first { $0.attribute("AXMain") as? Bool == true } ?? all.first
    }
    private func panel() -> Node? {
        if let focused = app.element("AXFocusedWindow"), focused.identifier == "open-panel" { return focused }
        for w in windows {
            if w.identifier == "open-panel" { return w }
            if let sheet = w.list("AXSheets").first(where: { $0.identifier == "open-panel" }) { return sheet }
            if let sheet = w.walk(skipRows: true, skipFileLists: true, limit: 75, match: { $0.identifier == "open-panel" }) { return sheet }
        }
        return nil
    }
    private func wait<T>(_ error: String, seconds: Double = 14, interval: UInt64 = 220, foreground: Bool = false,
                         _ condition: () throws -> T?) async throws -> T {
        let clock = ProcessInfo.processInfo
        var until = clock.systemUptime + seconds
        repeat {
            try ready()
            if foreground {
                let start = clock.systemUptime
                try await waitForFocus()
                until += clock.systemUptime - start
            }
            if let result = try condition() { return result }
            try await Task.sleep(nanoseconds: interval * 1_000_000)
        } while ProcessInfo.processInfo.systemUptime < until
        throw Problem(error)
    }
    // macOS may host the sheet outside Spotify. Match the panel's AX owner
    // before addressing the system service. Never post global keyboard events.
    private func panelHost() -> (pid_t,Node)? {
        let services = NSRunningApplication.runningApplications(
            withBundleIdentifier:"com.apple.appkit.xpc.openAndSavePanelService")
        let matches = services.compactMap { service -> (pid_t,Node)? in
            let host = Node(el: AXUIElementCreateApplication(service.processIdentifier))
            guard let main = host.element("AXFocusedWindow") ?? host.element("AXMainWindow"),
                  ["OpenPanel","GoToWindow"].contains(main.identifier), main.owner == pid else { return nil }
            return (service.processIdentifier,host)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func panelKey(_ code: CGKeyCode, flags: CGEventFlags = [], character: UniChar? = nil,
                          sheet: Node, field: Node? = nil) throws {
        try ready()
        let host = panelHost()
        if let field {
            guard code == 36, let current = locationField(), CFEqual(current.el, field.el),
                  current.owner == pid else { throw Problem("Поле пути Spotify закрыто.") }
        } else if code == 36 || !currentPanel(sheet) || locationField() != nil {
            throw Problem("Окно выбора файлов Spotify закрыто.")
        }
        let target = host?.0 ?? pid
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            else { throw Problem("Не удалось управлять выбором файлов.") }
            event.flags = flags
            if var symbol = character { event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &symbol) }
            event.postToPid(target)
            if down { Thread.sleep(forTimeInterval: 0.045) }
        }
    }
    private func currentPanel(_ sheet: Node) -> Bool {
        guard let current = app.element("AXFocusedWindow"), current.identifier == "open-panel",
              current.owner == pid else { return false }
        return CFEqual(current.el, sheet.el)
    }

    // During a Spaces transition isActive can be true before the player is
    // on screen. Check only Spotify window geometry, never window contents.
    private var onScreen: Bool {
        guard process.isActive, !process.isHidden else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String:Any]] else { return true }
        return list.contains {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let bounds = $0[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation:bounds) else { return false }
            return rect.width > 300 && rect.height > 200
        }
    }

    // AppKit still exposes an inactive sheet while withholding its focused
    // element and XPC window. Do not spend the panel timeout in that state.
    private func waitForFocus(_ sheet: Node? = nil) async throws {
        guard !onScreen else { return }
        await focusChanged?(true)
        let deadline = ProcessInfo.processInfo.systemUptime + 600
        while !onScreen {
            try ready()
            if let sheet, let current = panel(), !CFEqual(current.el, sheet.el) {
                throw Problem("Окно выбора файлов Spotify закрыто.")
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                throw Problem("Время ожидания истекло. Откройте Spotify и повторите импорт.")
            }
            try await Task.sleep(nanoseconds:300_000_000)
        }
        try ready()
        if let sheet, !currentPanel(sheet), locationField() == nil { throw Problem("Окно выбора файлов Spotify закрыто.") }
        await focusChanged?(false)
    }

    // Only repeat navigation, never Open or Import. Reacquire the service
    // after application switches and confirm focus belongs to this sheet.
    private func goToFolder(_ dir: URL, in sheet: Node) async throws {
        let error = "Не удалось открыть переход к папке. Оставьте Spotify на экране и повторите импорт."
        var path: Node?
        for (attempt, timeout) in [1.6, 2.4, 4.0].enumerated() {
            if let field = locationField() { path = field; break }
            let _: Bool = try await wait(error, seconds: 8, interval: 100, foreground: true) {
                if self.locationField() != nil { return true }
                guard self.currentPanel(sheet), sheet.named("CancelButton")?.enabled == true,
                      let focus = self.app.element("AXFocusedUIElement"), focus.owner == self.pid,
                      focus.role != "AXTextField" else { return nil }
                return true
            }
            if let field = locationField() { path = field; break }
            if attempt == 1 {
                try panelKey(44, character: 47, sheet: sheet)
            } else {
                try panelKey(5, flags: [.maskCommand,.maskShift], sheet: sheet)
            }
            let until = ProcessInfo.processInfo.systemUptime + timeout
            repeat {
                try await Task.sleep(nanoseconds: 100_000_000)
                try ready()
                path = locationField()
            } while path == nil && ProcessInfo.processInfo.systemUptime < until
            if path != nil { break }
        }
        let target = dir.path + "/"
        try await waitForFocus(sheet)
        guard let path, path.owner == pid else { throw Problem(error) }
        guard path.set("AXValue", target as CFString), path.string("AXValue") == target
        else { throw Problem("Не удалось выбрать временное расположение.") }
        try await Task.sleep(nanoseconds: 650_000_000)
        try await waitForFocus(sheet)
        guard path.string("AXValue") == target else { throw Problem("Адрес папки изменился.") }
        try panelKey(36, character: 13, sheet: sheet, field: path)
    }

    private func matchingTable(in sheet: Node, files: [URL]) -> (table: Node, rows: [Node])? {
        guard currentPanel(sheet) else { return nil }
        let wanted = Set(files.map { $0.standardizedFileURL.path })
        let capacity = BatchPlan.limit * BatchPlan.batchesPerFolder
        var matches = [Node]()
        let table = sheet.walk(skipFileLists: true) { node in
            guard ["AXOutline","AXTable"].contains(node.role) else { return false }
            let rows = node.list("AXRows")
            guard (files.count...capacity * 2 + 1).contains(rows.count) else { return false }
            matches = rows.filter { row in
                guard let url = row.audioURL(), url.isFileURL else { return false }
                return wanted.contains(url.standardizedFileURL.path)
            }
            return SpotifyUI.selectionIsExact(matches.compactMap { $0.audioURL() }, files)
        }
        guard let table else { return nil }
        return (table, matches)
    }
    private func locationField() -> Node? {
        for root in [app,panelHost()?.1].compactMap({$0}) {
            if let field = root.element("AXFocusedUIElement"), field.identifier == "PathTextField" { return field }
            if let sheet = root.element("AXFocusedWindow"), sheet.identifier == "GoToWindow",
               let field = sheet.named("PathTextField") { return field }
        }
        let all = windows
        if let sheet = all.first(where: { $0.identifier == "GoToWindow" }) { return sheet.named("PathTextField") }
        for w in all where w.identifier == "open-panel" {
            if let field = w.named("PathTextField") { return field }
        }
        return panel()?.named("PathTextField")
    }

    @MainActor func beginImport() {
        guard !process.isActive else { return }
        if NSApp?.isActive == true { NSApp.yieldActivation(to: process) }
        process.activate(options: [])
    }

    private func page(_ w: Node) -> Bool {
        w.walk(skipRows: true) { n in
            (n.role == "AXHeading" || n.role == "AXStaticText") && pageNames.contains(n.text)
        } != nil
    }

    private func importedTable(_ main: Node) -> Node? {
        main.walk(skipRows: true, match: {
            $0.string("AXSubrole") == "AXLandmarkRegion" && ["Импортировано","Imported","Imported files"].contains($0.text)
        })?.walk(skipRows: true, match: { $0.role == "AXTable" })
    }

    private func cloudTable(_ w: Node) -> (Node, Node, Int)? {
        guard let main = w.walk(skipRows: true, match: { $0.string("AXSubrole") == "AXLandmarkMain" }),
              main.walk(skipRows: true, match: { ["AXTextField","AXSearchField"].contains($0.role) }) == nil,
              let grid = importedTable(main), grid.attribute("AXElementBusy") as? Bool == false,
              let n = grid.attribute("AXARIARowCount") as? Int, n >= 1 else { return nil }
        let rows = grid.list("AXRows"), headers = grid.list("AXColumnHeaderUIElements")
        guard let header = rows.first, headers.count >= 2, rows.count <= n else { return nil }
        let cells = header.children
        guard cells.count == headers.count, zip(cells, headers).allSatisfy({ CFEqual($0.el, $1.el) }) else { return nil }
        return (main, grid, n - 1)
    }

    private func fileCount(_ w: Node, labels: [String], allowed: ClosedRange<Int>? = nil) throws -> Int? {
        guard let (_,_,count) = cloudTable(w), SpotifyUI.total(labels, emptyTable: count == 0) != nil else { return nil }
        // Avoid walking the table for each poll of the import button. If
        // the count overshoots, re-read the table and account for error rows.
        if let allowed, count > allowed.upperBound {
            return try snapshot().transferCount(in: allowed)
        }
        if let allowed, !allowed.contains(count) {
            throw Problem("Во время отправки изменился список файлов Spotify.")
        }
        return count
    }

    func snapshot(includeLocal: Bool = false) throws -> CloudSnapshot {
        try ready()
        guard let w = window, page(w), panel() == nil, w.button(importButtons) != nil,
              let (main, grid, count) = cloudTable(w) else {
            throw Problem("Не вижу таблицу «Импортировано». Закройте поиск и откройте «Добавленные файлы».")
        }
        var result = CloudSnapshot(count: count)
        var tables = [grid]
        if includeLocal {
            _ = main.walk(skipRows: true) { item in
                if item.role == "AXTable" && !CFEqual(item.el,grid.el) { tables.append(item) }
                return false
            }
        }
        for table in tables {
            for row in table.list("AXRows").dropFirst() {
                try Task.checkCancellation()
                let (cells,active) = row.importCells()
                result.add(cells, imported: CFEqual(table.el,grid.el), progress: active)
            }
        }
        return result
    }

    func completeSnapshot(includeLocal: Bool = false) async throws -> CloudSnapshot {
        let expected = try await library()
        var pages = ImportPages(total:expected)
        var stalled = 0
        var scrolled = false
        var local = Set<[String]>()
        while true {
            try ready()
            guard panel() == nil, let w = window, page(w), w.button(importButtons) != nil,
                  let (main,grid,total) = cloudTable(w), total == expected else {
                throw Problem("Во время сверки список Spotify изменился. Откройте «Добавленные файлы» и повторите.")
            }
            let before = pages.rows.count
            let mounted = grid.list("AXRows").dropFirst()
            var indexed = [(Int,Node)]()
            for (offset,row) in mounted.enumerated() {
                try Task.checkCancellation()
                guard let index = row.attribute("AXARIARowIndex") as? Int ?? (mounted.count == total ? offset+2 : nil) else { continue }
                indexed.append((index,row))
                if pages.rows[index] != nil { continue }
                let (cells,active) = row.importCells()
                try pages.record(index:index,cells:cells,progress:active)
            }
            guard grid.attribute("AXARIARowCount") as? Int == expected+1 else {
                throw Problem("Список изменился во время сверки. Повторите импорт.")
            }
            if includeLocal {
                _ = main.walk(skipRows:true) { node in
                    if node.role == "AXTable", !CFEqual(node.el,grid.el) {
                        for row in node.list("AXRows").dropFirst() {
                            let (cells,_) = row.importCells()
                            if cells.contains(where:CloudSnapshot.isError) { local.insert(cells) }
                        }
                    }
                    return false
                }
            }
            if pages.rows.count == total {
                var result = try pages.result()
                for cells in local { result.add(cells,imported:false,progress:false) }
                if scrolled, let button = w.button(importButtons) {
                    _ = AXUIElementPerformAction(button.el, "AXScrollToVisible" as CFString)
                }
                return result
            }
            stalled = before == pages.rows.count ? stalled+1 : 0
            guard stalled < 12 else { return try pages.result() }
            // Use only Spotify's own row action. No pointer, keyboard, or
            // scrolling in any other application's window.
            if let missing = (2..<(total+2)).first(where: { pages.rows[$0] == nil }),
               let first = indexed.first, let last = indexed.last {
                let edge = missing < first.0 ? first.1 : last.1
                if stalled.isMultiple(of:3) {
                    scrolled = true
                    _ = AXUIElementPerformAction(edge.el, "AXScrollToVisible" as CFString)
                }
            }
            try await Task.sleep(nanoseconds:240_000_000)
        }
    }

    func library() async throws -> Int {
        try ready()
        guard let w = window, panel() == nil, w.button(selectButtons) == nil else {
            throw Problem("Закройте открытый диалог Spotify и повторите.")
        }
        if !page(w) {
            guard let entry = w.walk(skipRows: true, match: { n in
                n.role == "AXRow" && pageNames.contains(where: { n.text == $0 || n.text.hasPrefix($0+" ") })
            }) else {
                throw Problem("Откройте «Добавленные файлы» в Spotify и повторите. Для первого импорта пройдите подсказку «Создать» → «Импорт в медиатеку».")
            }
            try entry.press()
        }
        var baseline = ImportBaseline()
        return try await wait("Не удалось определить число треков в Spotify. Дождитесь загрузки списка и закройте поиск, если он открыт.") {
            let now = ProcessInfo.processInfo.systemUptime
            guard let w = self.window, self.page(w), w.button(self.importButtons) != nil else {
                return baseline.observe(nil, now: now)
            }
            return baseline.observe(try self.fileCount(w, labels: w.labels(skipRows: true)), now: now)
        }
    }

    func prepare(_ files: [URL], allowedTotals: ClosedRange<Int>) async throws {
        try ready()
        // A background Spotify window may acknowledge AXPress but never
        // present the modal. Resume here before acquiring any button handles.
        try await waitForFocus()
        guard let dir = files.first?.deletingLastPathComponent(), files.allSatisfy({ $0.deletingLastPathComponent() == dir }),
              SpotifyUI.selectionIsExact(files, files), panel() == nil, let w = window, page(w),
              let start = w.button(importButtons) else { throw Problem("Проверьте раздел «Добавленные файлы» в Spotify.") }
        let labels = w.labels(skipRows: true)
        guard SpotifyUI.canContinue(labels), try fileCount(w, labels: labels, allowed: allowedTotals) != nil else {
            throw Problem("Список файлов Spotify изменился во время подготовки. Проверьте его перед импортом.")
        }
        try start.press()
        let pick: Node = try await wait("Не найдена кнопка «Выбрать файлы». Если Spotify показал подсказку, прочитайте её и закройте окно импорта.", foreground: true) {
            self.window?.button(self.selectButtons)
        }
        try pick.press()
        let sheet: Node = try await wait("Spotify не показал системный диалог.", foreground: true) { self.panel() }
        do {
            try await selectFiles(files, dir: dir, in: sheet)
        } catch {
            // Only dismiss the sheet opened by this attempt. Never act on a new
            // panel, an active path editor or a Spotify review with files in it.
            if currentPanel(sheet), locationField() == nil,
               let cancel = sheet.named("CancelButton"), ["Отменить","Отмена","Cancel"].contains(cancel.text) {
                try? cancel.press()
                if let empty = try? await wait("", seconds: 2, interval: 100, { () -> Node? in
                    guard self.panel() == nil, let w = self.window, w.button(self.selectButtons) != nil,
                          w.button(self.importButtons) == nil else { return nil }
                    return w.button(["Закрыть","Close"])
                }) { try? empty.press() }
            }
            throw error
        }
        let _: Node = try await review(files.count)
        lastDirectory = dir
    }

    private func selectFiles(_ files: [URL], dir: URL, in sheet: Node) async throws {
        // AppKit remembers the last folder. Usually batches 2…N need no keys.
        try await Task.sleep(nanoseconds: 400_000_000)
        func find(_ seconds: Double) async throws -> (table: Node, rows: [Node])? {
            let until = ProcessInfo.processInfo.systemUptime + seconds
            repeat {
                try ready()
                if let result = matchingTable(in: sheet, files: files) { return result }
                if ProcessInfo.processInfo.systemUptime >= until { return nil }
                try await Task.sleep(nanoseconds:140_000_000)
            } while true
        }
        let remembered = try await find(lastDirectory == dir ? 2 : 0)
        let table: Node, rows: [Node]
        if let remembered {
            (table,rows) = remembered
        } else {
            try await goToFolder(dir, in: sheet)
            (table,rows) = try await wait("Файлы не найдены в окне Spotify. Для выбора включите вид списком.", foreground: true) {
                self.matchingTable(in: sheet, files: files)
            }
        }
        guard SpotifyUI.selectionIsExact(rows.compactMap { $0.audioURL() }, files) else {
            throw Problem("Во время выбора изменился список файлов.")
        }
        _ = table.set("AXSelectedRows", rows.map(\.el) as CFArray)
        try await Task.sleep(nanoseconds: 250_000_000)
        if !SpotifyUI.selectionIsExact(table.list("AXSelectedRows").compactMap({ $0.audioURL() }), files) {
            for row in rows { _ = row.set("AXSelected", kCFBooleanTrue) }
            if table.list("AXSelectedRows").count != files.count, process.isActive,
               SpotifyUI.selectionIsExact(table.list("AXRows").compactMap({ $0.audioURL() }), files) {
                _ = table.set("AXFocused", kCFBooleanTrue)
                try panelKey(0, flags: [.maskCommand], sheet: sheet)
            }
        }
        let _: Bool = try await wait("Выделение не совпадает с партией. Файлы не отправлены.", seconds: 4, foreground: true) {
            let chosen = table.list("AXSelectedRows")
            return chosen.count == files.count && SpotifyUI.selectionIsExact(chosen.compactMap { $0.audioURL() }, files) ? true : nil
        }
        guard let current = matchingTable(in: sheet, files: files), CFEqual(current.table.el, table.el),
              let open = sheet.named("OKButton"), ["Открыть","Open"].contains(open.text),
              SpotifyUI.selectionIsExact(table.list("AXSelectedRows").compactMap({ $0.audioURL() }), files)
        else { throw Problem("Выбор изменился перед открытием.") }
        try open.press()
    }

    private func review(_ count: Int) async throws -> Node {
        try await wait("Состав очереди в Spotify не подтверждён. Проверьте окно импорта.", seconds: 35, foreground: true) {
            guard let w = self.window, self.panel() == nil, let submit = w.button(self.importButtons),
                  SpotifyUI.matchesReview(w.labels(skipRows: true), count: count) else { return nil }
            return submit
        }
    }

    func discardPreview(_ count: Int) async throws {
        _ = try await review(count)
        guard let close = window?.button(["Закрыть","Close"]) else { throw Problem("Закройте предпросмотр в Spotify.") }
        try close.press()
        try await waitForNextImport(seconds: 14)
    }

    func visibleMatches(_ files: [URL]) async throws -> Set<Int> {
        guard !files.isEmpty else { return [] }
        var labels = [ImportLabel]()
        for file in files { labels.append(try await ImportLabel.read(file)) }
        if let rows = settledRows {
            settledRows = nil
            return ImportLabel.confirmed(labels, rows:rows)
        }
        return ImportLabel.confirmed(labels, rows: try await completeSnapshot().completed)
    }

    // Only wait for the review to disappear and the library import action
    // to become available. An active upload is not a success or a blocker.
    func send(_ count: Int, allowedTotals: ClosedRange<Int>,
              checkpoint: () async throws -> Void) async throws {
        let button = try await review(count)
        try await checkpoint()
        try ready()
        guard let w = window, panel() == nil, let current = w.button(importButtons),
              CFEqual(current.el,button.el), SpotifyUI.matchesReview(w.labels(skipRows:true), count:count)
        else { throw Problem("Окно импорта изменилось. Проверьте очередь.") }
        try button.press()
        try await waitForNextImport(seconds: 120, allowedTotals: allowedTotals)
    }

    private func waitForNextImport(seconds: Double, allowedTotals: ClosedRange<Int>? = nil) async throws {
        let _: Bool = try await wait("Spotify не закрыл окно импорта. Проверьте очередь.", seconds: seconds, interval: 260, foreground: true) {
            guard let w = self.window, self.panel() == nil, self.page(w),
                  w.button(self.selectButtons) == nil, w.button(self.importButtons) != nil else { return nil }
            let texts = w.labels(skipRows: true)
            guard SpotifyUI.canContinue(texts), try self.fileCount(w, labels: texts, allowed: allowedTotals) != nil else { return nil }
            return true
        }
    }

    func settle(previous: Int, count: Int, progress: (Int) -> Void) async throws -> Int {
        var tracker = ImportProgress(previous: previous, count: count)
        var reported: Int?
        settledRows = nil
        let clock = ProcessInfo.processInfo
        let deadline = clock.systemUptime + 1200
        repeat {
            try ready()
            let state = try? snapshot()
            if let state {
                let n = state.successfulCount - previous
                if (0...count).contains(n), n != reported { reported = n; progress(n) }
            }
            if let added = try tracker.observe(state?.successfulCount, busy:state?.processing.isEmpty != true,
                                               now:clock.systemUptime) {
                // Off-screen rows can still be uploading even when the counter
                // is stable. Keep the files until every page is settled.
                do {
                    let all = try await completeSnapshot()
                    if all.successfulCount == previous + added {
                        settledRows = all.completed
                        return added
                    }
                } catch is ImportStillProcessing {
                    // The next poll starts a new stability interval.
                }
                tracker = ImportProgress(previous:previous,count:count)
            }
            try await Task.sleep(nanoseconds:2_000_000_000)
        } while clock.systemUptime < deadline
        throw Problem("Spotify не подтвердил импорт. Проверьте отправленные партии.")
    }
}
