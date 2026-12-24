import Foundation

public struct SidebarOrder: Codable {
    private var groups: [String: [String]] = [:]

    public init() {}

    public func sorted<T>(_ items: [T], in group: String, by key: KeyPath<T, String>) -> [T] {
        let positions = Dictionary((groups[group] ?? []).enumerated().map { ($0.element, $0.offset) },
                                   uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted { lhs, rhs in
            let a = positions[lhs.element[keyPath: key]] ?? Int.max
            let b = positions[rhs.element[keyPath: key]] ?? Int.max
            return a == b ? lhs.offset < rhs.offset : a < b
        }.map(\.element)
    }

    @discardableResult
    public mutating func move(_ source: String, onto target: String, in group: String, visible: [String]) -> Bool {
        guard source != target, Set(visible).count == visible.count,
              let from = visible.firstIndex(of: source), let to = visible.firstIndex(of: target) else { return false }
        var next = visible
        next.remove(at: from)
        next.insert(source, at: to)
        var stored = groups[group] ?? []
        let known = Set(stored)
        stored += visible.filter { !known.contains($0) }
        let affected = Set(visible)
        var replacement = next.makeIterator()
        groups[group] = stored.map { affected.contains($0) ? replacement.next() ?? $0 : $0 }
        return true
    }
}
