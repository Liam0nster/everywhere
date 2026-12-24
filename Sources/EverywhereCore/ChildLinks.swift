/// Which entries sit in which folder, kept as one linked list per folder.
///
/// Costs two `Int32`s per entry, far less than a dictionary of arrays. Entry
/// numbers index both columns, so every new entry must be appended here too.
struct ChildLinks {
    private var first: [Int32]
    private var next: [Int32]

    init(parent: [Int32], flags: [UInt8]) {
        func unset() -> [Int32] {
            var column: [Int32] = []
            column.reserveCapacity(EntryColumns.capacity(for: parent.count))
            column.append(contentsOf: repeatElement(-1, count: parent.count))
            return column
        }
        var first = unset()
        var next = unset()
        // Backwards, so that each list comes out in entry order.
        for i in parent.indices.reversed() where flags[i] & EntryFlags.deleted == 0 {
            let p = Int(parent[i])
            if p >= 0 {
                next[i] = first[p]
                first[p] = Int32(i)
            }
        }
        self.first = first
        self.next = next
    }

    /// Adds the next entry number to the front of its folder's list.
    mutating func append(parent: Int32) {
        let entry = Int32(next.count)
        first.append(-1)
        if parent >= 0 {
            next.append(first[Int(parent)])
            first[Int(parent)] = entry
        } else {
            next.append(-1)
        }
    }

    func firstChild(of parent: Int32, where matches: (Int32) -> Bool) -> Int32? {
        var child = first[Int(parent)]
        while child >= 0 {
            if matches(child) { return child }
            child = next[Int(child)]
        }
        return nil
    }

    func children(of parent: Int32) -> [Int32] {
        var found: [Int32] = []
        var child = first[Int(parent)]
        while child >= 0 {
            found.append(child)
            child = next[Int(child)]
        }
        return found
    }

    /// Empties a folder's list and returns what was in it.
    mutating func detachChildren(of parent: Int32) -> [Int32] {
        let found = children(of: parent)
        first[Int(parent)] = -1
        return found
    }

    mutating func unlink(_ entry: Int32, from parent: Int32) {
        if first[Int(parent)] == entry {
            first[Int(parent)] = next[Int(entry)]
            return
        }
        var previous = first[Int(parent)]
        while previous >= 0 {
            if next[Int(previous)] == entry {
                next[Int(previous)] = next[Int(entry)]
                return
            }
            previous = next[Int(previous)]
        }
    }
}
