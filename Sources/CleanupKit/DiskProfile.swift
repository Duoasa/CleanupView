/// Aggregate allocated space only. No file names or paths leave the index.
public struct DiskProfile: Sendable {
    public enum Category: Int, CaseIterable, Sendable {
        case users, applications, system, library, other

        init(directory: String) {
            switch directory {
            case "Users": self = .users
            case "Applications": self = .applications
            case "System": self = .system
            case "Library": self = .library
            default: self = .other
            }
        }
    }

    public struct Band: Sendable {
        public private(set) var bytes: Int64 = 0
        private var count: Int64 = 0
        public var meanFileSize: Double { Double(bytes) / Double(max(1, count)) }

        fileprivate mutating func add(_ size: Int64) {
            bytes += size
            count += 1
        }
    }

    public struct Group: Sendable {
        public let category: Category
        public let bands: [Band]
        public var bytes: Int64 { bands.reduce(0) { $0 + $1.bytes } }
    }

    let generation: String
    public let groups: [Group]
    public let bytes: Int64
    public let partial: Bool

    /// Eight subdivisions per power of two. Memory is bounded independently
    /// of file count, and each band retains the actual sum and mean file size.
    struct Histogram {
        private static let stride = Int64.bitWidth * 8
        private var bands = Array(repeating: Band(), count: Category.allCases.count * Self.stride)
        private(set) var bytes: Int64 = 0

        mutating func add(_ size: Int64, to category: Category) throws {
            guard size > 0, size <= Int64.max - bytes else { throw InventoryError.damaged }
            let exponent = Int64.bitWidth - 1 - size.leadingZeroBitCount
            let mantissa = Int((size >> (exponent - 3)) & 7)
            bands[category.rawValue * Self.stride + exponent * 8 + mantissa].add(size)
            bytes += size
        }

        var groups: [Group] {
            Category.allCases.compactMap { category in
                let start = category.rawValue * Self.stride
                let sizes = bands[start..<(start + Self.stride)].filter { $0.bytes > 0 }
                return sizes.isEmpty ? nil : Group(category: category, bands: sizes)
            }
        }
    }
}
