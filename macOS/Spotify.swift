import AppKit
import ApplicationServices
import AVFoundation

// Three idle observations confirm a full batch. A partial count must stop
// changing for 30 seconds before another file picker is allowed to open.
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
        let title = try await name?.load(.stringValue)
        return Self(title: normalized(title ?? file.deletingPathExtension().lastPathComponent), seconds: Int(duration))
    }
    func matches(_ row: [String]) -> Bool {
        guard !title.isEmpty, row.contains(title) else { return false }
        return row.contains { text in
            let parts = text.split(separator: ":")
            guard parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]),
                  (0...1440).contains(m), (0...59).contains(s) else { return false }
            return abs(60*m + s - seconds) <= 1
        }
    }
    static func confirmed(_ labels: [Self], rows: [[String]]) -> Set<Int> {
        var ids = Set<Int>()
        for row in rows {
            let hits = labels.indices.filter { labels[$0].matches(row) }
            if hits.count == 1 { ids.insert(hits[0]) }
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
    static func matchesReview(_ texts: [String], count: Int) -> Bool {
        let lines = Set(texts.map(normalized))
        guard (1...BatchPlan.limit).contains(count),
              !lines.isDisjoint(with: ["Импорт в медиатеку","Import to Your Library","Import to Library"]),
              !lines.isDisjoint(with: ["Импортировать", "Import"]) else { return false }
        let counters = lines.filter { $0.range(of: #"^\d+ (из|of) \d+$"#, options: .regularExpression) != nil }
        return counters.count == 1 && (counters.contains("1 из \(count)") || counters.contains("1 of \(count)"))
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
        guard enabled else { throw Problem("Кнопка «\(text)» сейчас недоступна.") }
        let result = AXUIElementPerformAction(el, "AXPress" as CFString)
        // A modal panel can prevent a synchronous reply. Always verify the next state; never press twice.
        guard result == .success || result == .cannotComplete else { throw Problem("Spotify не принял нажатие «\(text)».") }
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
    // macOS may add a non-file grouping row (for example "Today") to AXRows.
    func fileRows() -> [Node] { list("AXRows").filter { $0.audioURL() != nil } }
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
    private func wait<T>(_ error: String, seconds: Double = 14, interval: UInt64 = 220,
                         _ condition: () throws -> T?) async throws -> T {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            try ready()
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

    // The sheet can appear before its XPC service accepts keyboard input. Only
    // repeat navigation, never Open or Import. Reacquire the service on each try.
    private func goToFolder(_ dir: URL, in sheet: Node) async throws {
        let error = "Не удалось открыть переход к папке. Оставьте Spotify на экране и повторите импорт."
        var path: Node?
        for (attempt, timeout) in [1.6, 2.4, 4.0].enumerated() {
            if let field = locationField() { path = field; break }
            let _: Bool = try await wait(error, seconds: 4, interval: 100) {
                if self.locationField() != nil { return true }
                guard self.currentPanel(sheet), sheet.named("CancelButton")?.enabled == true,
                      let focus = self.app.element("AXFocusedUIElement"), focus.owner == self.pid,
                      focus.role != "AXTextField",
                      self.process.isActive || self.panelHost() != nil else { return nil }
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
        guard let path, path.owner == pid else { throw Problem(error) }
        guard path.set("AXValue", target as CFString), path.string("AXValue") == target
        else { throw Problem("Не удалось выбрать временное расположение.") }
        try await Task.sleep(nanoseconds: 650_000_000)
        guard path.string("AXValue") == target else { throw Problem("Адрес папки изменился.") }
        try panelKey(36, character: 13, sheet: sheet, field: path)
    }

    private func matchingTable(in sheet: Node, files: [URL]) -> Node? {
        guard currentPanel(sheet) else { return nil }
        return sheet.walk(skipFileLists: true) { node in
            guard ["AXOutline","AXTable"].contains(node.role) else { return false }
            let rows = node.list("AXRows")
            guard (files.count...files.count * 2 + 1).contains(rows.count) else { return false }
            return SpotifyUI.selectionIsExact(rows.compactMap { $0.audioURL() }, files)
        }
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

    @MainActor private func focusSpotify() {
        guard !process.isActive else { return }
        if NSApp?.isActive == true { NSApp.yieldActivation(to: process) }
        process.activate(options: [])
    }

    private func page(_ w: Node) -> Bool {
        w.walk(skipRows: true) { n in
            (n.role == "AXHeading" || n.role == "AXStaticText") && pageNames.contains(n.text)
        } != nil
    }

    private func emptyImportedTable(_ w: Node) -> Bool {
        // The sidebar also has a table. Only inspect the Imported region in
        // the main content, and require one actual row made of column headers.
        guard let main = w.walk(skipRows: true, match: { $0.string("AXSubrole") == "AXLandmarkMain" }),
              main.walk(skipRows: true, match: {
                  ["AXTextField","AXSearchField","AXProgressIndicator"].contains($0.role)
              }) == nil,
              let region = main.walk(skipRows: true, match: {
                  $0.string("AXSubrole") == "AXLandmarkRegion" && ["Импортировано","Imported","Imported files"].contains($0.text)
              }),
              let grid = region.walk(skipRows: true, match: { $0.role == "AXTable" }),
              grid.attribute("AXElementBusy") as? Bool == false,
              grid.attribute("AXARIARowCount") as? Int == 1 else { return false }
        let rows = grid.list("AXRows"), headers = grid.list("AXColumnHeaderUIElements")
        guard rows.count == 1, headers.count >= 2 else { return false }
        let cells = rows[0].children
        return cells.count == headers.count && zip(cells, headers).allSatisfy { CFEqual($0.el, $1.el) }
    }

    private func fileCount(_ w: Node, labels: [String]) -> Int? {
        SpotifyUI.total(labels, emptyTable: emptyImportedTable(w))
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
            return baseline.observe(self.fileCount(w, labels: w.labels(skipRows: true)), now: now)
        }
    }

    func prepare(_ files: [URL], expectedTotal: Int) async throws {
        try ready()
        await focusSpotify()
        guard let dir = files.first?.deletingLastPathComponent(), files.allSatisfy({ $0.deletingLastPathComponent() == dir }),
              SpotifyUI.selectionIsExact(files, files), panel() == nil, let w = window, page(w),
              let start = w.button(importButtons) else { throw Problem("Проверьте раздел «Добавленные файлы» в Spotify.") }
        if fileCount(w, labels: w.labels(skipRows: true)) != expectedTotal {
            throw Problem("Список файлов Spotify изменился во время подготовки. Проверьте его перед импортом.")
        }
        try start.press()
        let pick: Node = try await wait("Не найдена кнопка «Выбрать файлы». Если Spotify показал подсказку, прочитайте её и закройте окно импорта.") {
            self.window?.button(self.selectButtons)
        }
        try pick.press()
        let sheet: Node = try await wait("Spotify не показал системный диалог.") { self.panel() }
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
    }

    private func selectFiles(_ files: [URL], dir: URL, in sheet: Node) async throws {
        // AppKit remembers the last folder. Usually batches 2…N need no keys.
        try await Task.sleep(nanoseconds: 400_000_000)
        if matchingTable(in: sheet, files: files) == nil {
            try await goToFolder(dir, in: sheet)
        }
        let table: Node = try await wait("Файлы не найдены в окне Spotify. Для выбора включите вид списком.") {
            self.matchingTable(in: sheet, files: files)
        }
        let rows = table.fileRows()
        guard SpotifyUI.selectionIsExact(rows.compactMap { $0.audioURL() }, files) else {
            throw Problem("Во время выбора изменился список файлов.")
        }
        _ = table.set("AXSelectedRows", rows.map(\.el) as CFArray)
        try await Task.sleep(nanoseconds: 250_000_000)
        if !SpotifyUI.selectionIsExact(table.list("AXSelectedRows").compactMap({ $0.audioURL() }), files) {
            for row in rows { _ = row.set("AXSelected", kCFBooleanTrue) }
            if table.list("AXSelectedRows").count != files.count {
                _ = table.set("AXFocused", kCFBooleanTrue)
                try panelKey(0, flags: [.maskCommand], sheet: sheet)
            }
        }
        let _: Bool = try await wait("Выделение не совпадает с партией. Файлы не отправлены.", seconds: 4) {
            let chosen = table.list("AXSelectedRows")
            return chosen.count == files.count && SpotifyUI.selectionIsExact(chosen.compactMap { $0.audioURL() }, files) ? true : nil
        }
        guard let current = matchingTable(in: sheet, files: files), CFEqual(current.el, table.el),
              let open = sheet.named("OKButton"), ["Открыть","Open"].contains(open.text),
              SpotifyUI.selectionIsExact(table.list("AXSelectedRows").compactMap({ $0.audioURL() }), files)
        else { throw Problem("Выбор изменился перед открытием.") }
        try open.press()
    }

    private func review(_ count: Int) async throws -> Node {
        try await wait("Состав очереди в Spotify не подтверждён. Проверьте окно импорта.", seconds: 35) {
            guard let w = self.window, self.panel() == nil, let submit = w.button(self.importButtons),
                  SpotifyUI.matchesReview(w.labels(skipRows: true), count: count) else { return nil }
            return submit
        }
    }

    func discardPreview(_ count: Int) async throws {
        _ = try await review(count)
        guard let close = window?.button(["Закрыть","Close"]) else { throw Problem("Закройте предпросмотр в Spotify.") }
        try close.press()
        let _: Bool = try await wait("Не удалось закрыть предпросмотр.") {
            guard let w = self.window, self.page(w), w.button(self.importButtons) != nil else { return nil }
            return true
        }
    }

    func visibleMatches(_ files: [URL]) async throws -> Set<Int> {
        var labels = [ImportLabel]()
        for file in files { labels.append(try await ImportLabel.read(file)) }
        try ready()
        guard let w = window, page(w), panel() == nil, w.button(importButtons) != nil else { return [] }
        var rows = [[String]]()
        _ = w.walk(skipRows: true) { item in
            if item.role == "AXRow" {
                var cells = [String]()
                _ = item.walk(limit: 75) { cell in
                    if cell.role == "AXStaticText" { cells.append(cell.text) }
                    return false
                }
                if !cells.isEmpty { rows.append(cells) }
            }
            return false
        }
        return ImportLabel.confirmed(labels, rows: rows)
    }

    func send(_ count: Int, previous: Int, progress: (Int) -> Void = { _ in },
              checkpoint: () async throws -> Void) async throws -> Int {
        let button = try await review(count)
        try await checkpoint()
        try ready()
        try button.press()
        var tracker = ImportProgress(previous: previous, count: count)
        var reported: Int?
        return try await wait("Spotify не подтвердил новую партию. Сверьте «Добавленные файлы» перед продолжением.",
                              seconds: 1200, interval: 2000) {
            let time = ProcessInfo.processInfo.systemUptime
            guard let w = self.window, self.page(w), w.button(self.importButtons) != nil else {
                return try tracker.observe(nil, busy:true, now:time)
            }
            let texts = w.labels(skipRows: true)
            if texts.contains(where: { $0.range(of: #"не удалось импортировать|ошибка импорта|сбой импорта|не удалось загрузить|import failed|upload failed|couldn.t import"#, options: [.regularExpression,.caseInsensitive]) != nil }) {
                throw Problem("Spotify сообщил об ошибке. Проверьте последнюю партию.")
            }
            let busy = texts.contains { $0.range(of: #"загружается|идёт загрузка|идет загрузка|обрабатывается|обработка|processing|uploading"#, options: [.regularExpression,.caseInsensitive]) != nil }
            // A temporarily unmounted list during a refresh is not a deletion.
            let total = previous == 0 ? self.fileCount(w, labels: texts) : SpotifyUI.total(texts)
            if let total, total != reported, (0...count).contains(total - previous) {
                reported = total
                progress(total - previous)
            }
            return try tracker.observe(total, busy:busy, now:time)
        }
    }
}
