import Foundation

@inline(__always)
func asciiLower(_ b: UInt8) -> UInt8 { (b &- 65) < 26 ? b | 0x20 : b }

/// Case folding used for case-insensitive matching and name ordering.
enum Fold {
    /// Folds a search term the same way file names are folded.
    static func needle(_ s: String) -> [UInt8] {
        Array(s.precomposedStringWithCanonicalMapping.lowercased().utf8)
    }

    /// Folded form of a file name, or nil when it is byte-identical to the name.
    static func name(_ p: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
        var hasUpper = false
        for b in p {
            if b >= 0x80 { return nonASCII(p) }
            if (b &- 65) < 26 { hasUpper = true }
        }
        return hasUpper ? p.map(asciiLower) : nil
    }

    private static func nonASCII(_ p: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
        let folded = needle(String(decoding: p, as: UTF8.self))
        if folded.count == p.count, memcmp(folded, p.baseAddress, p.count) == 0 { return nil }
        guard folded.count <= Int(UInt16.max) else { return p.map(asciiLower) }
        return folded
    }
}

/// Whole-string wildcard match. `*` matches any run of bytes, `?` one character.
func globMatch(_ p: UnsafeBufferPointer<UInt8>, _ s: UnsafeBufferPointer<UInt8>) -> Bool {
    var pi = 0, si = 0, star = -1, mark = 0
    while si < s.count {
        if pi < p.count, p[pi] == 0x2A {
            star = pi; pi += 1; mark = si
        } else if pi < p.count, p[pi] == 0x3F {
            pi += 1; si += 1
            while si < s.count, s[si] & 0xC0 == 0x80 { si += 1 }
        } else if pi < p.count, p[pi] == s[si] {
            pi += 1; si += 1
        } else if star >= 0 {
            pi = star + 1; mark += 1; si = mark
        } else {
            return false
        }
    }
    while pi < p.count, p[pi] == 0x2A { pi += 1 }
    return pi == p.count
}

@inline(__always)
func compareBytes(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Int {
    let n = min(a.count, b.count)
    if n > 0 {
        let r = memcmp(a.baseAddress, b.baseAddress, n)
        if r != 0 { return Int(r) }
    }
    return a.count - b.count
}

/// A pointer that is valid to hold (never to dereference) for an empty buffer.
@inline(__always)
func basePointer<T>(_ b: UnsafeBufferPointer<T>) -> UnsafePointer<T> {
    b.baseAddress ?? UnsafePointer(bitPattern: MemoryLayout<T>.alignment)!
}

public func joinPath(_ dir: String, _ name: String) -> String {
    dir == "/" ? "/" + name : dir + "/" + name
}

/// True when `path` is `dir` or lies somewhere below it.
public func isPath(_ path: String, inside dir: String) -> Bool {
    path == dir || path.hasPrefix(dir == "/" ? "/" : dir + "/")
}
