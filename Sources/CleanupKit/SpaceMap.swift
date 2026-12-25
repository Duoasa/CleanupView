import Foundation

/// Area is proportional to allocated bytes. Bisect the long axis near half
/// the remaining weight, retaining input order as a stable tie breaker.
public enum SpaceMap {
    public struct Tile: Identifiable, Sendable {
        public let id: Int
        public let rect: CGRect
    }

    public static func tiles(bytes: [Int64], size: CGSize) -> [Tile] {
        let bounds = CGRect(origin: .zero, size: size)
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        let values = bytes.enumerated().filter { $0.element > 0 }.map { ($0.offset, Double($0.element)) }
        var result = [Tile]()
        func place(_ group: ArraySlice<(Int, Double)>, _ rect: CGRect, _ total: Double) {
            guard let first = group.first, total > 0 else { return }
            if group.count == 1 {
                result.append(Tile(id: first.0, rect: rect))
                return
            }
            var weight = first.1
            var cut = group.startIndex + 1
            while cut < group.endIndex - 1 {
                let next = weight + group[cut].1
                if abs(next - total / 2) > abs(weight - total / 2) { break }
                weight = next
                cut += 1
            }
            let wide = rect.width >= rect.height
            let length = (wide ? rect.width : rect.height) * (weight / total)
            let parts = rect.divided(atDistance: length, from: wide ? .minXEdge : .minYEdge)
            place(group[..<cut],parts.slice,weight)
            place(group[cut...],parts.remainder,total - weight)
        }
        place(values[...], bounds, values.reduce(0) { $0 + $1.1 })
        return result
    }
}
