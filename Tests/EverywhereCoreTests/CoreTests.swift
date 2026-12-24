import Foundation
import Testing
@testable import EverywhereCore

/// A throwaway folder tree on disk, removed when the fixture goes away.
final class Fixture {
    let root: String

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("everywhere-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = String(cString: realpath(base.path, nil)!)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    func path(_ relative: String) -> String { root + "/" + relative }

    func file(_ relative: String, size: Int = 0, modified: Date? = nil) throws {
        let url = URL(fileURLWithPath: path(relative))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    func folder(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    func scan(excludes: [String] = []) throws -> FileIndex {
        try #require(DiskScanner(roots: [root], excludes: excludes.map(path)).run())
    }

    /// Paths of the matches, relative to the fixture root, in result order.
    func find(_ query: String, in index: FileIndex, options: SearchOptions = SearchOptions(),
              sort: SortKey = .name, ascending: Bool = true) -> [String] {
        let hits = index.search(CompiledQuery(query, options: options), sort: sort, ascending: ascending) ?? []
        return hits.compactMap { index.path($0) }.filter { $0 != root }.map { String($0.dropFirst(root.count + 1)) }
    }
}

func standardTree() throws -> Fixture {
    let f = try Fixture()
    try f.file("Documents/Report Final.pdf", size: 2_000_000)
    try f.file("Documents/report draft.txt", size: 1_200)
    try f.file("Documents/Budget 2026.xlsx", size: 40_000)
    try f.file("Music/Song.MP3", size: 5_000_000)
    try f.file("Music/cover.jpg", size: 300_000)
    try f.file("Projects/app/main.swift", size: 900)
    try f.file("Projects/app/README.md", size: 0)
    try f.file("Projects/site/index.html", size: 4_096)
    try f.file("Résumé.pdf", size: 10)
    try f.folder("Projects/empty")
    return f
}

@Suite struct GlobTests {
    @Test(arguments: [
        ("*.txt", "notes.txt", true),
        ("*.txt", "notes.txt.bak", false),
        ("a?c", "abc", true),
        ("a?c", "aéc", true),
        ("a?c", "ac", false),
        ("*", "", true),
        ("a*b*c", "aXXbYYc", true),
        ("a*b*c", "aXXbYY", false),
        ("", "", true),
        ("", "x", false),
    ])
    func glob(pattern: String, text: String, expected: Bool) {
        let result = Array(pattern.utf8).withUnsafeBufferPointer { p in
            Array(text.utf8).withUnsafeBufferPointer { s in globMatch(p, s) }
        }
        #expect(result == expected)
    }
}

@Suite struct ScannerTests {
    @Test func indexesEveryFileAndFolder() throws {
        let f = try standardTree()
        let index = try f.scan()
        // 9 files, 6 folders, plus the root itself.
        #expect(index.count == 16)
        #expect(Set(f.find("", in: index)).count == 15)
    }

    @Test func resultsComeBackInNameOrder() throws {
        let f = try standardTree()
        let names = f.find("file:", in: try f.scan()).map { ($0 as NSString).lastPathComponent.lowercased() }
        #expect(names == names.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) })
    }

    @Test func skipsExcludedFolders() throws {
        let f = try standardTree()
        let index = try f.scan(excludes: ["Projects"])
        #expect(f.find("main.swift", in: index).isEmpty)
        #expect(f.find("Projects", in: index) == ["Projects"])
    }

    @Test func doesNotFollowSymlinks() throws {
        let f = try standardTree()
        try FileManager.default.createSymbolicLink(atPath: f.path("link"), withDestinationPath: f.path("Documents"))
        let index = try f.scan()
        #expect(f.find("Budget", in: index) == ["Documents/Budget 2026.xlsx"])
    }

    @Test func rowReportsMetadata() throws {
        let f = try standardTree()
        let index = try f.scan()
        let hit = try #require(index.search(CompiledQuery("cover.jpg"))?.first)
        let row = try #require(index.row(hit))
        #expect(row.name == "cover.jpg")
        #expect(row.parentPath == f.path("Music"))
        #expect(row.size == 300_000)
        #expect(!row.isDirectory)
    }

    @Test func dropsRootsCoveredByAnotherRoot() throws {
        let f = try standardTree()
        #expect(DiskScanner.normalize(roots: [f.root, f.path("Music"), "/no/such/folder"], excludes: []) == [f.root])
        #expect(DiskScanner.normalize(roots: [f.root, f.path("Music")], excludes: [f.path("Music")]).count == 2)
    }
}

@Suite struct QueryTests {
    let f: Fixture
    let index: FileIndex

    init() throws {
        f = try standardTree()
        index = try f.scan()
    }

    @Test func substringIgnoresCase() {
        #expect(Set(f.find("REPORT", in: index)) == ["Documents/Report Final.pdf", "Documents/report draft.txt"])
    }

    @Test func spaceMeansAnd() {
        #expect(f.find("report draft", in: index) == ["Documents/report draft.txt"])
    }

    @Test func pipeMeansOr() {
        #expect(Set(f.find("budget | cover", in: index)) == ["Documents/Budget 2026.xlsx", "Music/cover.jpg"])
        #expect(f.find("report final|draft pdf", in: index) == ["Documents/Report Final.pdf"])
    }

    @Test func bangMeansNot() {
        #expect(f.find("report !draft", in: index) == ["Documents/Report Final.pdf"])
    }

    @Test func quotesKeepSpaces() {
        #expect(f.find("\"report final\"", in: index) == ["Documents/Report Final.pdf"])
        #expect(f.find("\"final report\"", in: index).isEmpty)
    }

    @Test func wildcardsMatchTheWholeName() {
        #expect(f.find("*.swift", in: index) == ["Projects/app/main.swift"])
        #expect(f.find("main", in: index) == ["Projects/app/main.swift"])
        #expect(f.find("mai?", in: index).isEmpty)
    }

    @Test func slashSearchesThePath() {
        #expect(Set(f.find("app/", in: index)) == ["Projects/app/main.swift", "Projects/app/README.md"])
        #expect(f.find("path:site index", in: index) == ["Projects/site/index.html"])
    }

    @Test func matchPathOption() {
        let hits = f.find("music", in: index, options: SearchOptions(matchPath: true))
        #expect(Set(hits) == ["Music", "Music/Song.MP3", "Music/cover.jpg"])
    }

    @Test func caseSensitivity() {
        #expect(f.find("case:report", in: index) == ["Documents/report draft.txt"])
        #expect(f.find("Report", in: index, options: SearchOptions(matchCase: true)) == ["Documents/Report Final.pdf"])
    }

    @Test func extensions() {
        #expect(Set(f.find("ext:pdf;mp3", in: index)) == ["Documents/Report Final.pdf", "Music/Song.MP3", "Résumé.pdf"])
        #expect(f.find("ext:.jpg", in: index) == ["Music/cover.jpg"])
        #expect(f.find("audio:", in: index) == ["Music/Song.MP3"])
        #expect(f.find("doc:report !ext:txt", in: index) == ["Documents/Report Final.pdf"])
    }

    @Test func filesAndFolders() {
        #expect(Set(f.find("folder:", in: index)).count == 6)
        #expect(f.find("folder:emp", in: index) == ["Projects/empty"])
        #expect(f.find("file:app", in: index).isEmpty)
    }

    @Test func sizes() {
        #expect(Set(f.find("size:>1mb", in: index)) == ["Documents/Report Final.pdf", "Music/Song.MP3"])
        #expect(f.find("size:1kb..5kb", in: index).sorted() == ["Documents/report draft.txt", "Projects/site/index.html"])
        #expect(f.find("size:empty", in: index) == ["Projects/app/README.md"])
        #expect(f.find("size:4kb", in: index) == ["Projects/site/index.html"])
        #expect(f.find("size:nonsense", in: index).isEmpty)
    }

    @Test func regex() {
        #expect(f.find("regex:^main\\.", in: index) == ["Projects/app/main.swift"])
        #expect(f.find("^song", in: index, options: SearchOptions(regex: true)) == ["Music/Song.MP3"])
        #expect(f.find("regex:([", in: index).isEmpty)
    }

    @Test func anchors() {
        #expect(f.find("startwith:rep endwith:pdf", in: index) == ["Documents/Report Final.pdf"])
    }

    @Test func accentsMatchEitherNormalization() {
        #expect(f.find("résumé", in: index) == ["Résumé.pdf"])
        #expect(f.find("re\u{301}sume\u{301}", in: index) == ["Résumé.pdf"])
    }

    @Test func emptyAndWhitespaceMatchEverything() {
        #expect(CompiledQuery("").isEmpty)
        #expect(CompiledQuery("   ").isEmpty)
        #expect(CompiledQuery("|").isEmpty)
        #expect(!CompiledQuery("!").isEmpty)
    }
}

@Suite struct DateQueryTests {
    @Test func dateWordsAndRanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
        }
        let f = try Fixture()
        try f.file("today.txt", modified: day(2026, 6, 15))
        try f.file("yesterday.txt", modified: day(2026, 6, 14))
        try f.file("january.txt", modified: day(2026, 1, 20))
        try f.file("old.txt", modified: day(2024, 3, 1))
        let index = try f.scan()
        func find(_ text: String) -> [String] {
            let query = CompiledQuery("file: " + text, options: SearchOptions(), now: day(2026, 6, 15), calendar: calendar)
            return (index.search(query) ?? []).compactMap { index.row($0)?.name }.sorted()
        }
        #expect(find("dm:today") == ["today.txt"])
        #expect(find("dm:yesterday") == ["yesterday.txt"])
        #expect(find("dm:thismonth") == ["today.txt", "yesterday.txt"])
        #expect(find("dm:thisyear") == ["january.txt", "today.txt", "yesterday.txt"])
        #expect(find("dm:lastyear").isEmpty)
        #expect(find("dm:2024") == ["old.txt"])
        #expect(find("dm:2026-01") == ["january.txt"])
        #expect(find("dm:2026-06-14") == ["yesterday.txt"])
        #expect(find("dm:<2026") == ["old.txt"])
        #expect(find("dm:>=2026-06-14") == ["today.txt", "yesterday.txt"])
        #expect(find("dm:2024..2026-01") == ["january.txt", "old.txt"])
        #expect(find("dm:2026-13").isEmpty)
        #expect(find("dm:whenever").isEmpty)
    }
}

@Suite struct SortTests {
    @Test func sortsBySizeDateAndPath() throws {
        let f = try Fixture()
        try f.file("b/two.bin", size: 200, modified: Date(timeIntervalSince1970: 3_000))
        try f.file("a/three.bin", size: 300, modified: Date(timeIntervalSince1970: 1_000))
        try f.file("c/one.bin", size: 100, modified: Date(timeIntervalSince1970: 2_000))
        let index = try f.scan()
        #expect(f.find("ext:bin", in: index, sort: .size) == ["c/one.bin", "b/two.bin", "a/three.bin"])
        #expect(f.find("ext:bin", in: index, sort: .size, ascending: false) == ["a/three.bin", "b/two.bin", "c/one.bin"])
        #expect(f.find("ext:bin", in: index, sort: .dateModified) == ["a/three.bin", "c/one.bin", "b/two.bin"])
        #expect(f.find("ext:bin", in: index, sort: .path) == ["a/three.bin", "b/two.bin", "c/one.bin"])
        #expect(f.find("ext:bin", in: index, sort: .name) == ["c/one.bin", "a/three.bin", "b/two.bin"])
    }

    @Test func newFilesAreMergedIntoNameOrder() throws {
        let f = try Fixture()
        try f.file("alpha.txt")
        try f.file("gamma.txt")
        let index = try f.scan()
        try f.file("beta.txt")
        try f.file("Delta.txt")
        index.apply([(f.path("beta.txt"), false), (f.path("Delta.txt"), false)])
        #expect(f.find("ext:txt", in: index) == ["alpha.txt", "beta.txt", "Delta.txt", "gamma.txt"])
        #expect(f.find("ext:txt", in: index, ascending: false) == ["gamma.txt", "Delta.txt", "beta.txt", "alpha.txt"])
    }
}

@Suite struct LiveUpdateTests {
    @Test func addsNewFiles() throws {
        let f = try standardTree()
        let index = try f.scan()
        let before = index.changes
        try f.file("Documents/new note.txt", size: 77)
        #expect(index.apply([(f.path("Documents/new note.txt"), false)]))
        #expect(f.find("new note", in: index) == ["Documents/new note.txt"])
        #expect(index.count == 17)
        #expect(index.changes > before)
    }

    @Test func addsNewFolderWithItsContents() throws {
        let f = try standardTree()
        let index = try f.scan()
        try f.file("Downloads/archive/deep/file.zip")
        // Only the deepest path is reported; the missing ancestors must be picked up too.
        index.apply([(f.path("Downloads/archive/deep/file.zip"), false)])
        #expect(f.find("file.zip", in: index) == ["Downloads/archive/deep/file.zip"])
        #expect(f.find("folder:deep", in: index) == ["Downloads/archive/deep"])
        #expect(index.count == 20)
    }

    @Test func removesDeletedFolderAndEverythingBelow() throws {
        let f = try standardTree()
        let index = try f.scan()
        try FileManager.default.removeItem(atPath: f.path("Projects"))
        index.apply([(f.path("Projects"), false)])
        #expect(f.find("path:projects", in: index).isEmpty)
        #expect(index.count == 9)
    }

    @Test func followsRenames() throws {
        let f = try standardTree()
        let index = try f.scan()
        try FileManager.default.moveItem(atPath: f.path("Music"), toPath: f.path("Audio"))
        index.apply([(f.path("Music"), false), (f.path("Audio"), false)])
        #expect(f.find("cover.jpg", in: index) == ["Audio/cover.jpg"])
        #expect(f.find("folder:music", in: index).isEmpty)
        #expect(index.count == 16)
    }

    @Test(arguments: [true, false])
    func caseOnlyRenameLeavesOneEntry(oldNameFirst: Bool) throws {
        let f = try standardTree()
        let index = try f.scan()
        try FileManager.default.moveItem(atPath: f.path("Music/cover.jpg"), toPath: f.path("Music/COVER.jpg"))
        let events = [(f.path("Music/cover.jpg"), false), (f.path("Music/COVER.jpg"), false)]
        index.apply(oldNameFirst ? events : events.reversed())
        #expect(f.find("cover", in: index) == ["Music/COVER.jpg"])
        #expect(index.count == 16)
    }

    @Test func updatesSizeAndDate() throws {
        let f = try standardTree()
        let index = try f.scan()
        try f.file("Music/cover.jpg", size: 9, modified: Date(timeIntervalSince1970: 86_400))
        #expect(index.apply([(f.path("Music/cover.jpg"), false)]))
        let row = try #require(index.search(CompiledQuery("cover.jpg"))?.first.flatMap { index.row($0) })
        #expect(row.size == 9)
        #expect(row.modified == 86_400)
        #expect(!index.apply([(f.path("Music/cover.jpg"), false)]))
    }

    @Test func rescanCatchesUnreportedChanges() throws {
        let f = try standardTree()
        let index = try f.scan()
        try f.file("Music/b-side.mp3")
        try FileManager.default.removeItem(atPath: f.path("Music/cover.jpg"))
        index.apply([(f.path("Music"), true)])
        #expect(Set(f.find("path:music file:", in: index)) == ["Music/Song.MP3", "Music/b-side.mp3"])
        #expect(index.count == 16)
    }

    @Test func replacesFileWithFolder() throws {
        let f = try standardTree()
        let index = try f.scan()
        try FileManager.default.removeItem(atPath: f.path("Résumé.pdf"))
        try f.file("Résumé.pdf/page.txt")
        index.apply([(f.path("Résumé.pdf"), false)])
        #expect(f.find("folder:résumé", in: index) == ["Résumé.pdf"])
        #expect(f.find("page.txt", in: index) == ["Résumé.pdf/page.txt"])
    }

    @Test func keepsFolderListsRightThroughManyChanges() throws {
        let f = try Fixture()
        let names = (0..<20).map { "dir/item\($0).txt" }
        for name in names { try f.file(name) }
        let index = try f.scan()

        // Removes from the front, middle and end of the folder's list.
        for i in [0, 1, 9, 18, 19] {
            try FileManager.default.removeItem(atPath: f.path(names[i]))
            index.apply([(f.path(names[i]), false)])
        }
        try f.file("dir/later.txt")
        index.apply([(f.path("dir/later.txt"), false)])
        try FileManager.default.removeItem(atPath: f.path("dir/later.txt"))
        try f.file("dir/last.txt")
        index.apply([(f.path("dir/later.txt"), false), (f.path("dir/last.txt"), false)])

        #expect(index.count == 2 + 15 + 1)
        index.apply([(f.path("dir"), true)])
        #expect(index.count == 2 + 15 + 1)
        #expect(f.find("file:", in: index).count == 16)

        try FileManager.default.removeItem(atPath: f.path("dir"))
        index.apply([(f.path("dir"), false)])
        #expect(index.count == 1)
    }

    @Test func pathSortIncludesFoldersAddedLater() throws {
        let f = try Fixture()
        try f.file("b/x.bin")
        try f.file("d/x.bin")
        let index = try f.scan()
        try f.file("a/x.bin")
        try f.file("c/x.bin")
        index.apply([(f.path("a"), false)])
        index.apply([(f.path("c"), false)])
        // Folders found after the scan follow their older siblings, oldest first.
        #expect(f.find("ext:bin", in: index, sort: .path) == ["b/x.bin", "d/x.bin", "a/x.bin", "c/x.bin"])
    }

    @Test func ignoresPathsOutsideTheIndex() throws {
        let f = try standardTree()
        let index = try f.scan(excludes: ["Projects"])
        try f.file("Projects/app/extra.swift")
        #expect(!index.apply([(f.path("Projects/app/extra.swift"), false), ("/somewhere/else", false)]))
        #expect(!index.apply([(f.path("Documents/never-existed.txt"), false)]))
    }
}

@Suite struct CacheTests {
    func header(_ f: Fixture) -> IndexCache.Header {
        IndexCache.Header(eventID: 42, roots: [f.root], excludes: [], volumeIDs: [f.root: "id"])
    }

    @Test func roundTrips() throws {
        let f = try standardTree()
        let index = try f.scan()
        let cache = try Fixture()
        let url = URL(fileURLWithPath: cache.path("index.bin"))
        try IndexCache.save(index, header: header(f), to: url)

        let loaded = try #require(IndexCache.load(from: url))
        #expect(loaded.header.eventID == 42)
        #expect(loaded.header.roots == [f.root])
        #expect(loaded.index.count == index.count)
        #expect(f.find("", in: loaded.index) == f.find("", in: index))
        #expect(f.find("report !draft", in: loaded.index) == ["Documents/Report Final.pdf"])

        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func leavesRoomForNewFiles() throws {
        let f = try standardTree()
        let scanned = try f.scan()
        let cache = try Fixture()
        let url = URL(fileURLWithPath: cache.path("index.bin"))
        try IndexCache.save(scanned, header: header(f), to: url)
        let loaded = try #require(IndexCache.load(from: url)).index
        for index in [scanned, loaded] {
            #expect(index.columns.parent.capacity > index.columns.count)
            #expect(index.columns.blob.capacity > index.columns.blob.count)
        }
    }

    @Test func compactsAFragmentedIndexOnLoad() throws {
        let f = try standardTree()
        let index = try f.scan()
        try FileManager.default.removeItem(atPath: f.path("Projects"))
        try f.file("aaa.txt")
        index.apply([(f.path("Projects"), false), (f.path("aaa.txt"), false)])
        let cache = try Fixture()
        let url = URL(fileURLWithPath: cache.path("index.bin"))
        try IndexCache.save(index, header: header(f), to: url)

        let loaded = try #require(IndexCache.load(from: url)).index
        #expect(loaded.count == 10)
        #expect(loaded.fragmentation == 0)
        #expect(f.find("", in: loaded) == f.find("", in: index))
        #expect(f.find("", in: loaded).first == "aaa.txt")
    }

    @Test func rejectsDamagedFiles() throws {
        let f = try standardTree()
        let cache = try Fixture()
        let url = URL(fileURLWithPath: cache.path("index.bin"))
        try IndexCache.save(try f.scan(), header: header(f), to: url)
        let good = try Data(contentsOf: url)

        #expect(IndexCache.load(from: URL(fileURLWithPath: cache.path("missing.bin"))) == nil)

        try good.prefix(good.count - 5).write(to: url)
        #expect(IndexCache.load(from: url) == nil)

        try Data("not an index".utf8).write(to: url)
        #expect(IndexCache.load(from: url) == nil)

        // Point an entry's parent far outside the index.
        var bad = good
        let parentColumn = good.count - 16 * (8 + 4 + 1) - 16 * 4
        bad.replaceSubrange(parentColumn..<parentColumn + 4, with: [0xFF, 0xFF, 0xFF, 0x7F])
        try bad.write(to: url)
        #expect(IndexCache.load(from: url) == nil)
    }
}

@Suite struct WatcherTests {
    @Test func reportsNewFiles() async throws {
        let f = try Fixture()
        let queue = DispatchQueue(label: "watcher-test")
        let seen = Seen()
        let watcher = try #require(FileWatcher(paths: [f.root], since: nil, queue: queue) { events, _ in
            seen.add(events.map(\.path))
        })
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try f.file("hello.txt")
        for _ in 0..<50 where !seen.paths.contains(f.path("hello.txt")) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(seen.paths.contains(f.path("hello.txt")))
        #expect(FileWatcher.volumeID(for: f.root) != nil)
    }
}

@Suite struct DoubleTapTests {
    typealias Step = (DoubleTapDetector.Change, TimeInterval, UInt64)

    /// Feeds the steps and reports whether the last one fired (and no earlier one did).
    func fires(_ steps: [Step]) -> Bool {
        var detector = DoubleTapDetector()
        var results: [Bool] = []
        for (change, time, activity) in steps {
            results.append(detector.handle(change, at: time, activity: activity))
        }
        return results.last == true && !results.dropLast().contains(true)
    }

    @Test func twoQuickTapsFire() {
        #expect(fires([(.targetOnly, 0, 5), (.none, 0.1, 5), (.targetOnly, 0.2, 5), (.none, 0.3, 5)]))
    }

    @Test func singleTapDoesNotFire() {
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.1, 5)]))
    }

    @Test func slowSecondTapDoesNotFire() {
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.1, 5), (.targetOnly, 0.6, 5), (.none, 0.7, 5)]))
    }

    @Test func heldKeyDoesNotFire() {
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.5, 5), (.targetOnly, 0.6, 5), (.none, 0.7, 5)]))
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.1, 5), (.targetOnly, 0.2, 5), (.none, 0.9, 5)]))
    }

    @Test func keyPressedMeanwhileDoesNotFire() {
        // ⌘C then ⌘V: the activity counter moved.
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.1, 6), (.targetOnly, 0.2, 6), (.none, 0.3, 7)]))
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.1, 5), (.targetOnly, 0.2, 5), (.none, 0.3, 6)]))
    }

    @Test func otherModifierDoesNotFire() {
        #expect(!fires([(.targetOnly, 0, 5), (.other, 0.05, 5), (.none, 0.1, 5), (.targetOnly, 0.2, 5), (.none, 0.3, 5)]))
        #expect(!fires([(.targetOnly, 0, 5), (.none, 0.1, 5), (.targetOnly, 0.2, 5), (.other, 0.25, 5), (.none, 0.3, 5)]))
    }

    @Test func recoversAfterAFailedAttempt() {
        #expect(fires([(.targetOnly, 0, 5), (.none, 0.1, 6),
                       (.targetOnly, 1.0, 6), (.none, 1.1, 6), (.targetOnly, 1.2, 6), (.none, 1.3, 6)]))
    }

    @Test func thirdTapStartsOver() {
        var detector = DoubleTapDetector()
        let steps: [Step] = [(.targetOnly, 0, 5), (.none, 0.1, 5), (.targetOnly, 0.2, 5), (.none, 0.3, 5),
                             (.targetOnly, 0.4, 5), (.none, 0.5, 5)]
        let results = steps.map { detector.handle($0.0, at: $0.1, activity: $0.2) }
        #expect(results == [false, false, false, true, false, false])
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Set<String> = []
    var paths: Set<String> { lock.withLock { stored } }
    func add(_ new: [String]) { lock.withLock { stored.formUnion(new) } }
}
