import Foundation
import CryptoKit

func expectFailure<T>(_ body: () throws -> T) {
    do { _ = try body(); fatalError("Expected a rejection") } catch { }
}

@main
struct Tests {
    static func main() throws {
        let fm = FileManager.default
        let catalog = try JSONDecoder().decode(LibraryIndex.self, from: Data(contentsOf: URL(fileURLWithPath: "catalog/replacements.json")))
        let tmp = fm.temporaryDirectory.appendingPathComponent("OriginTest-" + UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: tmp) }
        let sample = Array(catalog.rows.prefix(118))
        let plan = BatchPlan(sample)
        precondition(plan.groups.map(\.count) == Array(repeating: 10,count:11) + [8])
        precondition(plan.groups.flatMap { $0 }.map(\.id) == sample.map(\.id))
        for size in [0,1,9,10,11,20,21,118] {
            let groups = BatchPlan(Array(sample.prefix(size))).groups
            precondition(groups.count == (size+9)/10 && groups.allSatisfy{ (1...10).contains($0.count) })
        }
        let source = try catalog.rows.first(where: { $0.id == "78121932" })!.source
        precondition(source.absoluteString == "https://raw.githubusercontent.com/fcensor-data/FkCensorData_06/refs/heads/main/tracks/78121932")
        let bytes = Data("ID3Origin synthetic audio header".utf8)
        let oid = Insecure.SHA1.hash(data: Data("blob \(bytes.count)\0".utf8)+bytes).map{String(format:"%02x",$0)}.joined()
        let rec = Recording(id:"1", title:"../demo", artist:"Origin",storage:"02",oid:oid,bytes:bytes.count)
        let path = try rec.save(bytes,in:tmp)
        precondition(path.deletingLastPathComponent().standardizedFileURL.path == tmp.standardizedFileURL.path)
        expectFailure { try rec.save(bytes,in:tmp) }
        var bad = bytes
        bad[7] ^= 1
        expectFailure { try rec.verify(bad) }
        expectFailure { try rec.verify(bytes.dropLast()) }
        let invalid = Recording(id:"../1",title:"",artist:"",storage:"02",oid:oid,bytes:bytes.count)
        expectFailure { try invalid.source }
        let index = LibraryIndex(revision:"demo",rows:[rec,rec])
        let dedup = try index.decode(URL(string:"origin-import://queue/demo/2/Aw")!)
        let manual = try index.decode(LibraryIndex.manualSelection("Origin1.demo.2.Aw"))
        precondition(manual.map(\.id) == dedup.map(\.id))
        expectFailure { try LibraryIndex.manualSelection("https://example.org/song") }
        expectFailure { try LibraryIndex.manualSelection("Origin1.demo.1../xx") }
        precondition(dedup.count == 1)
        for link in ["origin-import://queue/old/1/AQ","origin-import://queue/demo/2/AQ","origin-import://queue/demo/1/AQ?url=x","origin-import://queue/demo/1/BQ","origin-import://queue/demo/0/AA","https://queue/demo/1/AQ"] {
            expectFailure { try index.decode(URL(string:link)!) }
        }
        var journal = Checkpoint()
        try journal.beforePress([rec])
        var restored = try JSONDecoder().decode(Checkpoint.self, from: JSONEncoder().encode(journal))
        expectFailure { try restored.beforePress([rec]) }
        restored.accepted()
        expectFailure { try restored.beforePress([rec]) }
        precondition(SpotifyUI.selectionIsExact([path],[path]))
        precondition(!SpotifyUI.selectionIsExact([path,path],[path]))
        precondition(!SpotifyUI.selectionIsExact([path],[tmp]))
        precondition(!SpotifyUI.selectionIsExact([],[]))
        // A remembered picker can have the same basenames in a stale folder.
        let current = tmp.appendingPathComponent("current", isDirectory: true)
        try fm.createDirectory(at: current, withIntermediateDirectories: false)
        let other = try rec.save(bytes, in: current)
        precondition(!SpotifyUI.selectionIsExact([path], [other]))
        precondition(!SpotifyUI.selectionIsExact([other, path], [other]))
        precondition(!SpotifyUI.selectionIsExact([path, path], [path, other]))
        // Clearing the journal must not turn a filename into proof of a match.
        let reset = Checkpoint()
        precondition(reset.verifiedBatch([path], among: [rec])?.first?.0.id == rec.id)
        precondition(reset.verifiedBatch([path], among: sample) == nil)
        precondition(reset.verifiedBatch([path, other], among: [rec]) == nil)
        precondition(reset.verifiedBatch([path, current], among: [rec]) == nil)
        try bad.write(to: other)
        precondition(reset.verifiedBatch([other], among: [rec]) == nil)
        var prepared = journal
        prepared.preparedHashes = [rec.oid: try Checkpoint.digest(other)]
        precondition(prepared.verifiedBatch([other], among: [rec])?.count == 1)
        precondition(prepared.verifiedBatch([path], among: [rec]) == nil)
        prepared.uncertain = ["different"]
        precondition(prepared.verifiedBatch([other], among: [rec]) == nil)
        precondition(SpotifyUI.total(["2 объекта","•","Использовано часов импорта: 0 из 100"]) == 2)
        precondition(SpotifyUI.total(["1 232 объекта • Использовано часов импорта: 1 из 100"]) == 1232)
        precondition(SpotifyUI.total(["25 треков","Импортировать"]) == nil)
        // Empty Spotify libraries omit the file count while the quota and
        // the column header remain. A rounded-down hours quota is not a count.
        let empty = ["Добавленные файлы", "Использовано часов импорта: 0 из 100", "Импортировать", "Импортировано"]
        precondition(SpotifyUI.total(empty) == nil)
        precondition(SpotifyUI.total(empty, emptyTable: true) == 0)
        precondition(SpotifyUI.total(["0 of 100 import hours used"]) == nil)
        precondition(SpotifyUI.total(["12 of 100 import hours used"], emptyTable: true) == 0)
        precondition(SpotifyUI.total(["1 item", "0 of 100 import hours used"], emptyTable: true) == 1)
        precondition(SpotifyUI.total(["13 объектов"] + empty, emptyTable: true) == 13)
        // A retry can temporarily put a second copy of each old error into
        // Imported. Local failures are included in Spotify's summary only.
        var retrying = CloudSnapshot(count: 53)
        for i in 1...4 {
            retrying.add(["Track \(i)", "Ошибка импорта. • Повтори попытку."], imported: true, progress: false)
            retrying.add(["Track \(i)", "Загружаем…"], imported: true, progress: true)
        }
        retrying.add(["Another", "Import failed"], imported: false, progress: false)
        let adjusted = try retrying.transferCount(in: 29...49)
        precondition(adjusted == 49 && retrying.processing.count == 4)
        expectFailure { try retrying.transferCount(in: 29...48) }
        expectFailure { try retrying.transferCount(in: 50...53) }
        expectFailure { try CloudSnapshot(count: 53).transferCount(in: 29...49) }
        precondition(SpotifyUI.total(["Импортировать"], emptyTable: true) == nil)
        precondition(SpotifyUI.total(empty + ["Загрузка…"], emptyTable: true) == nil)
        precondition(SpotifyUI.total(empty + ["Failed to load"], emptyTable: true) == nil)
        var baseline = ImportBaseline()
        precondition(baseline.observe(0, now: 0) == nil)
        precondition(baseline.observe(0, now: 0.9) == nil)
        precondition(baseline.observe(nil, now: 1.1) == nil)
        precondition(baseline.observe(0, now: 1.5) == nil)
        precondition(baseline.observe(13, now: 1.8) == 13)
        precondition(baseline.observe(0, now: 3) == nil)
        precondition(baseline.observe(0, now: 4.3) == 0)
        var firstUpload = ImportProgress(previous: 0, count: 10)
        for (i,total) in [0,0,1,6,10,10,10].enumerated() {
            let added = try firstUpload.observe(total, busy: false, now: Double(i*2))
            precondition(added == (i == 6 ? 10 : nil))
        }
        // First ten sent at 2, only nine arrived. Do not retry, or require 12 for the next group.
        var receipt = ImportProgress(previous:2,count:10)
        func observe(_ n:Int?, _ now:Double, _ busy:Bool = false) -> Int? {
            try! receipt.observe(n,busy:busy,now:now)
        }
        precondition(observe(11,0) == nil && observe(11,28) == nil && observe(11,30,true) == nil)
        precondition(observe(11,32) == nil && observe(11,35) == nil && observe(11,61) == nil)
        precondition(observe(11,62) == 9)
        receipt = ImportProgress(previous:11,count:10)
        precondition(observe(20,0) == nil && observe(20,3) == nil && observe(21,30) == nil)
        precondition(observe(21,32) == nil && observe(21,34) == 10)
        expectFailure { try receipt.observe(22,busy:false,now:36) }
        receipt = ImportProgress(previous:21,count:1)
        precondition(observe(21,0) == nil && observe(21,5) == nil)
        expectFailure { try receipt.observe(21,busy:false,now:91) }
        let labels = [ImportLabel(title:"A",seconds:33),ImportLabel(title:"B",seconds:140)]
        precondition(ImportLabel.confirmed(labels, rows:[["A","0:33"],["B","1:00"]]) == [0])
        precondition(ImportLabel.confirmed([labels[0],labels[0]],rows:[["A","0:33"]]).isEmpty)
        // Pages can overlap and the playing row has no leading row number.
        var pages = ImportPages(total: 3)
        let a = ["1","\u{feff}Example","Uploader","Release","Today","2:33"]
        let b = ["Someone else","Uploader","Example","Today","2:33"]
        let c = ["3","Other","Artist","Record","Today","0:48"]
        try pages.record(index:3,cells:b,progress:false)
        try pages.record(index:4,cells:c,progress:false)
        expectFailure { try pages.result() }
        try pages.record(index:3,cells:b,progress:false)
        expectFailure { try pages.record(index:1,cells:a,progress:false) }
        expectFailure { try pages.record(index:2,cells:a,progress:true) }
        try pages.record(index:2,cells:a,progress:false)
        let complete = try pages.result()
        let exact = Recording(id:"91",title:"example",artist:"Artist",storage:"01",oid:"one",bytes:1,durationMs:154000,album:"Release")
        let wrong = Recording(id:"92",title:"Example",artist:"Artist",storage:"01",oid:"two",bytes:1,durationMs:153000,album:"Different")
        let ambiguous = Recording(id:"93",title:"example",artist:"Artist",storage:"01",oid:"three",bytes:1,durationMs:153000,album:"Release")
        precondition(complete.completed == [a,b,c])
        precondition(complete.existing(in:[exact,wrong]) == ["one"])
        precondition(complete.existing(in:[exact,ambiguous]).isEmpty)
        var localOnly = CloudSnapshot(count:0)
        localOnly.add(a,imported:false,progress:false)
        precondition(localOnly.existing(in:[exact]).isEmpty)
        precondition(!ImportLabel.catalog(exact).matches(b))
        let numeric = ImportLabel(title:"2021",seconds:128)
        precondition(numeric.matches(["","2021","Uploader","Release","Today","2:08"]))
        precondition(!numeric.matches(["2021","Different","Artist","Release","Today","2:08"]))
        precondition(!numeric.matches(["Different","2021","Release","Today","2:08"]))
        precondition(!ImportLabel.catalog(exact).matches(["Another","Example","Release","Today","2:33"]))
        precondition(numeric.matches(["8","2021","Uploader","Today","2:08"]))
        var partial = Checkpoint()
        try partial.beforePress(plan.groups[0])
        let matched = Set(plan.groups[0].prefix(9).map(\.oid))
        partial.accepted(confirmed:matched)
        precondition(partial.submitted.count==9 && partial.uncertain.isEmpty)
        try partial.beforePress(plan.groups[1])
        precondition(partial.uncertain.count==10)
        let modal = ["Импорт в медиатеку","Импортировать","1 из 10"]
        precondition(SpotifyUI.matchesReview(modal,count:10))
        precondition(!SpotifyUI.matchesReview(modal,count:11))
        precondition(!SpotifyUI.matchesReview(modal,count:9))
        precondition(!SpotifyUI.matchesReview(["Импортировать","1 из 10"],count:10))
        precondition(!SpotifyUI.matchesReview(["Импорт в медиатеку","Импортировать"],count:1))
        if let file = ProcessInfo.processInfo.environment["ORIGIN_TEST_LINK"] {
            let url = URL(string: try String(contentsOfFile:file,encoding:.utf8))!
            let decoded = try catalog.decode(url)
            let code = try String(contentsOfFile:file + ".code", encoding:.utf8)
            let manualTracks = try catalog.decode(LibraryIndex.manualSelection(code))
            precondition(manualTracks.map(\.id) == decoded.map(\.id))
            precondition(decoded.count == 118 && BatchPlan(decoded).groups.count == 12)
            print("Web → Swift: 118 tracks in 12 batches")
        }
        print("Mac queue, catalog validation, integrity, exact selection, review, recovery OK")
    }
}
