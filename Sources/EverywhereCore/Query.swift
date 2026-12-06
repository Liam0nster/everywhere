import Foundation

public struct SearchOptions: Equatable, Sendable {
    public var matchCase = false
    public var matchPath = false
    public var regex = false

    public init(matchCase: Bool = false, matchPath: Bool = false, regex: Bool = false) {
        self.matchCase = matchCase
        self.matchPath = matchPath
        self.regex = regex
    }
}

/// One condition on a single file or folder.
enum Test {
    case substring(UnsafeBufferPointer<UInt8>, caseSensitive: Bool, path: Bool)
    case glob(UnsafeBufferPointer<UInt8>, caseSensitive: Bool, path: Bool)
    case prefix(UnsafeBufferPointer<UInt8>, caseSensitive: Bool)
    case suffix(UnsafeBufferPointer<UInt8>, caseSensitive: Bool)
    case regex(NSRegularExpression, path: Bool)
    case ext([UnsafeBufferPointer<UInt8>])
    /// Inclusive byte range.
    case size(Int64, Int64)
    /// Seconds since 1970, lower bound inclusive, upper bound exclusive.
    case modified(Int64, Int64)
    case file
    case folder
    case never

    var cost: Int {
        switch self {
        case .file, .folder, .never, .size, .modified: return 0
        case .ext, .prefix, .suffix: return 1
        case .substring(_, _, let path), .glob(_, _, let path): return path ? 4 : 2
        case .regex: return 5
        }
    }
}

struct Term {
    var negate = false
    var tests: [Test] = []
    var cost: Int { tests.map(\.cost).max() ?? 0 }
}

final class MatchScratch {
    static let capacity = 8192
    let lowBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
    let caseBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
    var lowPath: UnsafeBufferPointer<UInt8>?
    var casePath: UnsafeBufferPointer<UInt8>?

    deinit {
        lowBuffer.deallocate()
        caseBuffer.deallocate()
    }
}

/// `Test` laid out as plain data, so the search loop touches no reference counts.
struct FlatTest {
    enum Kind: UInt8 { case substring, glob, prefix, suffix, regex, ext, size, modified, file, folder, never }
    var kind: Kind
    var caseSensitive = false
    var path = false
    var bytes = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    var lo: Int64 = 0
    var hi: Int64 = 0
    var regex: Unmanaged<NSRegularExpression>?
    /// Range in the query's extension table.
    var extStart = 0
    var extCount = 0
}

struct FlatTerm {
    var negate: Bool
    var start: Int
    var count: Int
}

struct FlatGroup {
    var start: Int
    var count: Int
}

/// A parsed search, ready to test against index entries from any thread.
///
/// Syntax (after voidtools Everything): space = AND, `|` = OR, `!` = NOT,
/// `"quoted phrase"`, `*` and `?` wildcards, and `name:value` functions.
public final class CompiledQuery {
    /// AND of groups; each group is an OR of terms; each term is an AND of tests.
    private let groups: UnsafeMutableBufferPointer<FlatGroup>
    private let terms: UnsafeMutableBufferPointer<FlatTerm>
    private let tests: UnsafeMutableBufferPointer<FlatTest>
    private let extensions: UnsafeMutableBufferPointer<UnsafeBufferPointer<UInt8>>
    private let owned: [UnsafeMutableBufferPointer<UInt8>]
    private let regexes: [NSRegularExpression]

    /// True when the query matches everything.
    public var isEmpty: Bool { groups.count == 0 }

    public convenience init(_ text: String, options: SearchOptions = SearchOptions()) {
        self.init(text, options: options, now: Date(), calendar: .current)
    }

    public init(_ text: String, options: SearchOptions, now: Date, calendar: Calendar) {
        var parser = Parser(options: options, now: now, calendar: calendar)
        let parsed = parser.parse(text).sorted { a, b in
            (a.map(\.cost).max() ?? 0) < (b.map(\.cost).max() ?? 0)
        }
        owned = parser.owned

        var flatGroups: [FlatGroup] = [], flatTerms: [FlatTerm] = [], flatTests: [FlatTest] = []
        var extTable: [UnsafeBufferPointer<UInt8>] = []
        var kept: [NSRegularExpression] = []
        for group in parsed {
            flatGroups.append(FlatGroup(start: flatTerms.count, count: group.count))
            for term in group {
                flatTerms.append(FlatTerm(negate: term.negate, start: flatTests.count, count: term.tests.count))
                for test in term.tests.sorted(by: { $0.cost < $1.cost }) {
                    switch test {
                    case .substring(let b, let cs, let path):
                        flatTests.append(FlatTest(kind: .substring, caseSensitive: cs, path: path, bytes: b))
                    case .glob(let b, let cs, let path):
                        flatTests.append(FlatTest(kind: .glob, caseSensitive: cs, path: path, bytes: b))
                    case .prefix(let b, let cs):
                        flatTests.append(FlatTest(kind: .prefix, caseSensitive: cs, bytes: b))
                    case .suffix(let b, let cs):
                        flatTests.append(FlatTest(kind: .suffix, caseSensitive: cs, bytes: b))
                    case .regex(let regex, let path):
                        kept.append(regex)
                        flatTests.append(FlatTest(kind: .regex, path: path, regex: Unmanaged.passUnretained(regex)))
                    case .ext(let list):
                        flatTests.append(FlatTest(kind: .ext, extStart: extTable.count, extCount: list.count))
                        extTable.append(contentsOf: list)
                    case .size(let lo, let hi):
                        flatTests.append(FlatTest(kind: .size, lo: lo, hi: hi))
                    case .modified(let lo, let hi):
                        flatTests.append(FlatTest(kind: .modified, lo: lo, hi: hi))
                    case .file: flatTests.append(FlatTest(kind: .file))
                    case .folder: flatTests.append(FlatTest(kind: .folder))
                    case .never: flatTests.append(FlatTest(kind: .never))
                    }
                }
            }
        }
        regexes = kept
        func copy<T>(_ array: [T]) -> UnsafeMutableBufferPointer<T> {
            let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: max(1, array.count))
            _ = buffer.initialize(from: array)
            return UnsafeMutableBufferPointer(start: buffer.baseAddress, count: array.count)
        }
        groups = copy(flatGroups)
        terms = copy(flatTerms)
        tests = copy(flatTests)
        extensions = copy(extTable)
    }

    deinit {
        owned.forEach { $0.deallocate() }
        groups.baseAddress?.deallocate()
        terms.baseAddress?.deallocate()
        tests.baseAddress?.deallocate()
        extensions.baseAddress?.deallocate()
    }

    func matches(_ i: Int, _ v: RawView, _ scratch: MatchScratch) -> Bool {
        let groupCount = groups.count
        if groupCount == 0 { return true }
        let groups = self.groups.baseAddress!, terms = self.terms.baseAddress!, tests = self.tests.baseAddress!
        scratch.lowPath = nil
        scratch.casePath = nil
        for g in 0..<groupCount {
            let group = groups[g]
            var any = false
            for t in group.start..<group.start + group.count {
                let term = terms[t]
                var all = true
                for k in term.start..<term.start + term.count where !evaluate(tests + k, i, v, scratch) {
                    all = false
                    break
                }
                if all != term.negate { any = true; break }
            }
            if !any { return false }
        }
        return true
    }

    @inline(__always)
    private func subject(_ i: Int, _ v: RawView, _ s: MatchScratch,
                         caseSensitive: Bool, path: Bool) -> UnsafeBufferPointer<UInt8> {
        guard path else { return caseSensitive ? v.name(i) : v.low(i) }
        if caseSensitive {
            if let p = s.casePath { return p }
            let p = v.path(i, lower: false, into: s.caseBuffer)
            s.casePath = p
            return p
        }
        if let p = s.lowPath { return p }
        let p = v.path(i, lower: true, into: s.lowBuffer)
        s.lowPath = p
        return p
    }

    @inline(__always)
    private func evaluate(_ test: UnsafePointer<FlatTest>, _ i: Int, _ v: RawView, _ s: MatchScratch) -> Bool {
        let needle = test.pointee.bytes
        switch test.pointee.kind {
        case .substring:
            let hay = subject(i, v, s, caseSensitive: test.pointee.caseSensitive, path: test.pointee.path)
            if needle.count == 0 { return true }
            if hay.count < needle.count { return false }
            return memmem(hay.baseAddress, hay.count, needle.baseAddress, needle.count) != nil
        case .glob:
            return globMatch(needle, subject(i, v, s, caseSensitive: test.pointee.caseSensitive,
                                             path: test.pointee.path))
        case .prefix:
            let hay = test.pointee.caseSensitive ? v.name(i) : v.low(i)
            return hay.count >= needle.count && memcmp(hay.baseAddress, needle.baseAddress, needle.count) == 0
        case .suffix:
            let hay = test.pointee.caseSensitive ? v.name(i) : v.low(i)
            return hay.count >= needle.count
                && memcmp(hay.baseAddress! + (hay.count - needle.count), needle.baseAddress, needle.count) == 0
        case .regex:
            guard let regex = test.pointee.regex?.takeUnretainedValue() else { return false }
            let text = String(decoding: subject(i, v, s, caseSensitive: true, path: test.pointee.path),
                              as: UTF8.self)
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        case .ext:
            let low = v.low(i)
            var dot = low.count - 1
            while dot > 0, low[dot] != 0x2E { dot -= 1 }
            guard dot > 0 else { return false }
            let ext = UnsafeBufferPointer(rebasing: low[(dot + 1)...])
            let table = extensions.baseAddress!
            for k in test.pointee.extStart..<test.pointee.extStart + test.pointee.extCount
            where compareBytes(table[k], ext) == 0 {
                return true
            }
            return false
        case .size:
            let size = v.size[i]
            return size >= test.pointee.lo && size <= test.pointee.hi
        case .modified:
            let t = Int64(v.mtime[i])
            return t >= test.pointee.lo && t < test.pointee.hi
        case .file:
            return v.flags[i] & EntryFlags.directory == 0
        case .folder:
            return v.flags[i] & EntryFlags.directory != 0
        case .never:
            return false
        }
    }
}

// MARK: - Parsing

private struct Parser {
    let options: SearchOptions
    let now: Date
    let calendar: Calendar
    var owned: [UnsafeMutableBufferPointer<UInt8>] = []

    static let typeMacros: [String: [String]] = [
        "audio": ["aac", "aif", "aiff", "flac", "m4a", "mid", "midi", "mp3", "ogg", "opus", "wav", "wma"],
        "video": ["avi", "flv", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "webm", "wmv"],
        "pic": ["avif", "bmp", "gif", "heic", "ico", "jpeg", "jpg", "png", "psd", "raw", "svg", "tif", "tiff", "webp"],
        "doc": ["csv", "doc", "docx", "epub", "key", "md", "numbers", "odt", "pages", "pdf", "ppt", "pptx",
                "rtf", "txt", "xls", "xlsx"],
        "zip": ["7z", "bz2", "dmg", "gz", "iso", "pkg", "rar", "tar", "tgz", "xz", "zip", "zst"],
        "exe": ["app", "command", "pkg", "sh", "workflow"],
    ]

    static let sizeNames: [String: (Int64, Int64)] = [
        "empty": (0, 0),
        "tiny": (0, 10 << 10),
        "small": (10 << 10 + 1, 100 << 10),
        "medium": (100 << 10 + 1, 1 << 20),
        "large": (1 << 20 + 1, 16 << 20),
        "huge": (16 << 20 + 1, 128 << 20),
        "gigantic": (128 << 20 + 1, .max),
    ]

    mutating func parse(_ text: String) -> [[Term]] {
        if options.regex {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return [] }
            return [[Term(tests: [regexTest(trimmed, caseSensitive: options.matchCase, path: options.matchPath)])]]
        }

        var groups: [[Term]] = []
        var joinNext = false
        for token in tokenize(text) {
            if token.isOr {
                joinNext = !groups.isEmpty
                continue
            }
            guard let term = term(token.text) else { continue }
            if joinNext, !groups.isEmpty {
                groups[groups.count - 1].append(term)
            } else {
                groups.append([term])
            }
            joinNext = false
        }
        return groups
    }

    private func tokenize(_ text: String) -> [(text: String, isOr: Bool)] {
        var tokens: [(String, Bool)] = []
        var current = ""
        var started = false
        var quoted = false
        func flush(_ tokens: inout [(String, Bool)], _ current: inout String, _ started: inout Bool) {
            if started { tokens.append((current, false)) }
            current = ""
            started = false
        }
        for ch in text {
            if ch == "\"" {
                quoted.toggle()
                started = true
            } else if quoted {
                current.append(ch)
            } else if ch == "|" {
                flush(&tokens, &current, &started)
                tokens.append(("", true))
            } else if ch.isWhitespace {
                flush(&tokens, &current, &started)
            } else {
                current.append(ch)
                started = true
            }
        }
        flush(&tokens, &current, &started)
        return tokens
    }

    private mutating func term(_ raw: String) -> Term? {
        var text = Substring(raw)
        var term = Term()
        if text.hasPrefix("!"), text.count > 1 {
            term.negate = true
            text = text.dropFirst()
        }

        var caseSensitive = options.matchCase
        var path = options.matchPath
        var regex = false
        var anchor = 0  // 1 = starts with, 2 = ends with

        while let colon = text.firstIndex(of: ":") {
            let name = text[..<colon].lowercased()
            let value = text[text.index(after: colon)...]
            switch name {
            case "case": caseSensitive = true
            case "nocase": caseSensitive = false
            case "path": path = true
            case "nopath": path = false
            case "regex": regex = true
            case "startwith": anchor = 1
            case "endwith": anchor = 2
            case "file": term.tests.append(.file)
            case "folder": term.tests.append(.folder)
            case "ext":
                let list = value.split(separator: ";").map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) }
                term.tests.append(list.isEmpty ? .never : .ext(list.map { own(Fold.needle($0)) }))
                return term
            case "size":
                guard let range = sizeRange(String(value)) else { term.tests.append(.never); return term }
                term.tests.append(.file)
                term.tests.append(.size(range.0, range.1))
                return term
            case "dm", "datemodified":
                guard let range = dateRange(String(value)) else { term.tests.append(.never); return term }
                term.tests.append(.modified(range.0, range.1))
                return term
            default:
                guard let extensions = Self.typeMacros[name] else {
                    return finish(&term, text, caseSensitive, path, regex, anchor)
                }
                term.tests.append(.ext(extensions.map { own(Array($0.utf8)) }))
            }
            text = value
        }
        return finish(&term, text, caseSensitive, path, regex, anchor)
    }

    private mutating func finish(_ term: inout Term, _ value: Substring, _ caseSensitive: Bool,
                                 _ path: Bool, _ regex: Bool, _ anchor: Int) -> Term? {
        guard !value.isEmpty else { return term.tests.isEmpty ? nil : term }
        let text = String(value)
        if regex {
            term.tests.append(regexTest(text, caseSensitive: caseSensitive, path: path))
            return term
        }
        let onPath = path || text.contains("/")
        let bytes = caseSensitive ? Array(text.precomposedStringWithCanonicalMapping.utf8) : Fold.needle(text)
        if text.contains("*") || text.contains("?") {
            term.tests.append(.glob(own(bytes), caseSensitive: caseSensitive, path: onPath))
        } else if anchor == 1 {
            term.tests.append(.prefix(own(bytes), caseSensitive: caseSensitive))
        } else if anchor == 2 {
            term.tests.append(.suffix(own(bytes), caseSensitive: caseSensitive))
        } else {
            term.tests.append(.substring(own(bytes), caseSensitive: caseSensitive, path: onPath))
        }
        return term
    }

    private func regexTest(_ pattern: String, caseSensitive: Bool, path: Bool) -> Test {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: caseSensitive ? [] : [.caseInsensitive]) else {
            return .never
        }
        return .regex(regex, path: path)
    }

    private mutating func own(_ bytes: [UInt8]) -> UnsafeBufferPointer<UInt8> {
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(1, bytes.count))
        _ = buffer.initialize(from: bytes)
        owned.append(buffer)
        return UnsafeBufferPointer(start: buffer.baseAddress, count: bytes.count)
    }

    // MARK: size:

    private func sizeRange(_ text: String) -> (Int64, Int64)? {
        let value = text.lowercased()
        if let named = Self.sizeNames[value] { return named }
        if let dots = value.range(of: "..") {
            guard let lo = bytes(String(value[..<dots.lowerBound])),
                  let hi = bytes(String(value[dots.upperBound...])) else { return nil }
            return (lo.value, hi.value)
        }
        for (op, length) in [(">=", 2), ("<=", 2), (">", 1), ("<", 1), ("=", 1)] where value.hasPrefix(op) {
            guard let b = bytes(String(value.dropFirst(length))) else { return nil }
            switch op {
            case ">=": return (b.value, .max)
            case "<=": return (0, b.value)
            case ">": return (b.value + 1, .max)
            case "<": return (0, b.value - 1)
            default: return (b.value, b.value)
            }
        }
        guard let b = bytes(value) else { return nil }
        // "size:5mb" means anything that would display as 5 MB.
        return (b.value, b.value + b.unit - 1)
    }

    private func bytes(_ text: String) -> (value: Int64, unit: Int64)? {
        let units: [(String, Int64)] = [("tb", 1 << 40), ("gb", 1 << 30), ("mb", 1 << 20), ("kb", 1 << 10), ("b", 1)]
        var number = text
        var unit: Int64 = 1
        for (suffix, multiplier) in units where text.hasSuffix(suffix) {
            number = String(text.dropLast(suffix.count))
            unit = multiplier
            break
        }
        guard let n = Double(number), n >= 0, n.isFinite, n * Double(unit) < 9e18 else { return nil }
        return (Int64(n * Double(unit)), unit)
    }

    // MARK: dm:

    private func dateRange(_ text: String) -> (Int64, Int64)? {
        let value = text.lowercased()
        if let dots = value.range(of: "..") {
            guard let lo = interval(String(value[..<dots.lowerBound])),
                  let hi = interval(String(value[dots.upperBound...])) else { return nil }
            return (lo.0, hi.1)
        }
        for (op, length) in [(">=", 2), ("<=", 2), (">", 1), ("<", 1), ("=", 1)] where value.hasPrefix(op) {
            guard let d = interval(String(value.dropFirst(length))) else { return nil }
            switch op {
            case ">=": return (d.0, .max)
            case "<=": return (0, d.1)
            case ">": return (d.1, .max)
            case "<": return (0, d.0)
            default: return d
            }
        }
        return interval(value)
    }

    /// The span of time a date word or a `YYYY[-MM[-DD]]` date covers.
    private func interval(_ text: String) -> (Int64, Int64)? {
        func span(_ component: Calendar.Component, offset: Int = 0) -> (Int64, Int64)? {
            guard let this = calendar.dateInterval(of: component, for: now),
                  let start = calendar.date(byAdding: component, value: offset, to: this.start),
                  let end = calendar.date(byAdding: component, value: 1, to: start) else { return nil }
            return (Int64(start.timeIntervalSince1970), Int64(end.timeIntervalSince1970))
        }
        switch text {
        case "today": return span(.day)
        case "yesterday": return span(.day, offset: -1)
        case "thisweek": return span(.weekOfYear)
        case "lastweek": return span(.weekOfYear, offset: -1)
        case "thismonth": return span(.month)
        case "lastmonth": return span(.month, offset: -1)
        case "thisyear": return span(.year)
        case "lastyear": return span(.year, offset: -1)
        default: break
        }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil), let year = parts[0],
              (1970...9999).contains(year) else { return nil }
        var components = DateComponents(year: year, month: 1, day: 1)
        var unit = Calendar.Component.year
        if parts.count >= 2, let month = parts[1] {
            guard (1...12).contains(month) else { return nil }
            components.month = month
            unit = .month
        }
        if parts.count == 3, let day = parts[2] {
            guard (1...31).contains(day) else { return nil }
            components.day = day
            unit = .day
        }
        guard let start = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: start) == components
                  || calendar.component(.day, from: start) == components.day,
              let end = calendar.date(byAdding: unit, value: 1, to: start) else { return nil }
        return (Int64(start.timeIntervalSince1970), Int64(end.timeIntervalSince1970))
    }
}
