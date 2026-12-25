import CleanupKit
import SwiftUI

/// The horizontal coordinate is a turn clockwise from twelve o'clock. The
/// vertical coordinate is *area* from the hub, so a rectangle maps to an
/// annular sector with the same fraction of the disk, even at the rim.
struct DiskSurface: Sendable {
    static let inner = 62.0
    static let outer = 200.0
    static let diameter = outer * 2
    static let turn = 2 * Double.pi
    private static let gap = 0.84
    private static let pitch = (outer - inner) / 24
    private static let span = outer * outer - inner * inner

    enum Kind: Hashable {
        case files(DiskProfile.Category), available, unclassified, used
    }

    struct Sector: Sendable {
        let kind: Kind
        let bytes: Int64
        let rect: CGRect
        let pixels: [Pixel]
        var angle: Double { rect.midX * turn }

        // Outer arcs expand away from the hub. Anchor inner arcs nearer
        // their edge so they can grow without covering the next track.
        var zoomAnchor: UnitPoint {
            guard rect.maxY < 1 else { return .center }
            let distance = sqrt(inner * inner + rect.maxY * span) * 0.72 / diameter
            return UnitPoint(x: 0.5 + distance * sin(angle), y: 0.5 - distance * cos(angle))
        }
    }

    struct Pixel: Sendable {
        let path: Path
        let position: Double
        let offset: CGSize
        var level: Int
        var color: CGColor { grayscale[level] }
    }

    private struct Entry {
        let kind: Kind
        let bytes: Int64
        var bands: [DiskProfile.Band] = []
    }

    let sectors: [Sector]

    init(capacity: Int64, available: Int64, profile: DiskProfile?) {
        let used = capacity - available
        var entries = [Entry]()
        // A stale snapshot or shared APFS extents can exceed current usage.
        // Never rescale measured file sizes or display negative free space.
        if let profile, profile.bytes > 0, profile.bytes <= used {
            entries = profile.groups.map { Entry(kind: .files($0.category), bytes: $0.bytes, bands: $0.bands) }
            if profile.bytes < used { entries.append(Entry(kind: .unclassified, bytes: used - profile.bytes)) }
        } else {
            if used > 0 { entries.append(Entry(kind: .used, bytes: used)) }
        }
        entries.sort { $0.bytes > $1.bytes }
        sectors = Self.layout(entries, available: available, capacity: Double(capacity))
    }

    private static func layout(_ entries: [Entry], available: Int64, capacity: Double) -> [Sector] {
        var result = [Sector]()
        func add(_ entry: Entry, _ rect: CGRect) {
            guard rect.width > 0, rect.height > 0 else { return }
            result.append(Sector(kind: entry.kind, bytes: entry.bytes, rect: rect,
                                 pixels: pixels(in: rect, entry: entry)))
        }
        // Reserve one uninterrupted wedge from twelve o'clock, hub to rim.
        // Only occupied space participates in the radial subdivision below.
        var start = Double(available) / capacity
        if available > 0 {
            add(Entry(kind: .available, bytes: available), CGRect(x: 0, y: 0, width: start, height: 1))
        }
        guard !entries.isEmpty else { return result }

        // Keep the largest region on the outer edge. Split the used arc in
        // two only when both groups can contain at least two categories.
        let groupCount = entries.count >= 4 ? 2 : 1
        for side in (0..<groupCount).reversed() {
            let group = entries.indices.filter { $0 % groupCount == side }.map { entries[$0] }
            let primary = group[0]
            let rest = group.dropFirst().reduce(0.0) { $0 + Double($1.bytes) }
            let total = Double(primary.bytes) + rest
            let width = total / capacity
            let depth = rest / total
            add(primary, CGRect(x: start, y: side == 0 ? depth : 0, width: width,
                                height: Double(primary.bytes) / total))
            var x = start
            for entry in group.dropFirst() {
                let angle = width * Double(entry.bytes) / rest
                add(entry, CGRect(x: x, y: side == 0 ? 0 : 1 - depth, width: angle, height: depth))
                x += angle
            }
            start += width
        }
        return result
    }

    func hit(_ location: CGPoint, size: CGFloat) -> Int? {
        guard size > 0 else { return nil }
        let x = (location.x / size - 0.5) * Self.diameter
        let y = (location.y / size - 0.5) * Self.diameter
        let angle = atan2(x, -y) / Self.turn
        let area = (x * x + y * y - Self.inner * Self.inner) / Self.span
        let point = CGPoint(x: angle < 0 ? angle + 1 : angle, y: area)
        return sectors.firstIndex { $0.rect.contains(point) }
    }

    private static func pixels(in rect: CGRect, entry: Entry) -> [Pixel] {
        let lower = sqrt(inner * inner + rect.minY * span)
        let upper = sqrt(inner * inner + rect.maxY * span)
        let rows = max(1, Int(((upper - lower) / pitch).rounded()))
        let columns = max(1, Int((216 * rect.width).rounded()))
        let dr = (upper - lower) / Double(rows)
        let da = turn * rect.width / Double(columns)
        let halfHeight = (dr - min(gap, dr * 0.5)) / 2
        let radial = rect.minY > 0 ? 1.6 : (rect.maxY < 1 ? -1.6 : 0)
        var cells = [(pixel: Pixel, weight: Double, order: Double)]()
        cells.reserveCapacity(rows * columns)
        for row in 0..<rows {
            let v = (Double(row) + 0.5) / Double(rows)
            let r = lower + dr * (Double(row) + 0.5)
            let halfAngle = (da - min(gap / r, da * 0.5)) / 2
            for col in 0..<columns {
                let u = (Double(col) + 0.5) / Double(columns)
                let position = rect.minX + u * rect.width
                let angle = turn * position - .pi / 2
                let a = angle - halfAngle, b = angle + halfAngle
                let shape = CGMutablePath()
                shape.addArc(center: .zero, radius: r + halfHeight, startAngle: a, endAngle: b, clockwise: false)
                shape.addArc(center: .zero, radius: r - halfHeight, startAngle: b, endAngle: a, clockwise: true)
                shape.closeSubpath()
                // Open the seams in screen units without stretching any cell.
                // Interior arcs slide toward the hub and exterior arcs toward the rim.
                let tangent = rect.width == 1 ? 0 : (1 - 2 * u) * min(1.6, r * rect.width)
                let offset = CGSize(width: radial * cos(angle) - tangent * sin(angle),
                                    height: radial * sin(angle) + tangent * cos(angle))
                let pixel = Pixel(path: Path(shape), position: position, offset: offset, level: 0)
                // Pack large files into a local arc. Interleave neighboring
                // size bands to avoid stripes without modifying any colors.
                let distance = max(abs(u - 0.60), abs(v - 0.52) * 0.47)
                let stagger = (row * 5 + col * 3 + row * col * 7) % 17
                cells.append((pixel, r * dr * da, distance + 0.006 * Double(stagger)))
            }
        }
        if !entry.bands.isEmpty { cells.sort { $0.order > $1.order } }
        let bytesPerArea = Double(entry.bytes) / cells.reduce(0) { $0 + $1.weight }
        var heat = FileHeat(bands: entry.bands)
        return cells.map { cell in
            var pixel = cell.pixel
            switch entry.kind {
            case .available: pixel.level = 34
            case .unclassified: pixel.level = 66
            case .used: pixel.level = 144
            case .files:
                let value = heat.consume(bytes: cell.weight * bytesPerArea)
                pixel.level = 72 + Int((value * 183).rounded())
            }
            return pixel
        }
    }

    private static let grayscale = (0...255).map { level in
        let white = Double(level) / 255
        return CGColor(srgbRed: white, green: white, blue: white, alpha: 1)
    }
}

/// Compare on a logarithmic scale within one category. A cell crossing size
/// bands receives their byte-weighted average, including fractional end cells.
struct FileHeat {
    private let bands: [(bytes: Double, value: Double)]
    private var index = 0
    private var remaining: Double

    init(bands: [DiskProfile.Band]) {
        let low = log2(bands.first?.meanFileSize ?? 1)
        let high = log2(bands.last?.meanFileSize ?? 1)
        self.bands = bands.map { band in
            let size = log2(band.meanFileSize)
            let value = high > low ? 0.08 + 0.92 * pow((size - low) / (high - low), 1.65) : 0.48
            return (Double(band.bytes), value)
        }
        remaining = self.bands.first?.bytes ?? 0
    }

    mutating func consume(bytes: Double) -> Double {
        guard bytes > 0, !bands.isEmpty else { return 0 }
        var left = bytes, total = 0.0
        while left > 0 {
            let take = index == bands.count - 1 ? left : min(left, remaining)
            total += take * bands[index].value
            left -= take
            remaining -= take
            if remaining <= 0, index + 1 < bands.count {
                index += 1
                remaining = bands[index].bytes
            }
        }
        return min(1, max(0, total / bytes))
    }
}

/// A straight radial front measured in turns. The first pass starts with no
/// trail before twelve o'clock, and a one-shot pass drains instead of wrapping.
struct ScanTrail {
    static let period = 1.85
    private static let length = 0.17
    static let duration = period * (1 + length)
    private let head: Double
    private let wrap: Bool

    init(elapsed: TimeInterval, repeating: Bool) {
        let turns = max(0, elapsed) / Self.period
        wrap = repeating && turns >= 1
        head = wrap ? turns.truncatingRemainder(dividingBy: 1) : turns
    }

    func color(at position: Double) -> CGColor? {
        var age = head - position
        if age < 0 && wrap { age += 1 }
        guard age >= 0, age < Self.length else { return nil }
        return Self.colors[Int(age / Self.length * Double(Self.colors.count - 1))]
    }

    private static let colors: [CGColor] = {
        let stops: [SIMD3<Double>] = [
            .init(255, 246, 181), .init(255, 161, 90), .init(255, 98, 176),
            .init(173, 99, 255), .init(93, 133, 255), .init(88, 213, 255)
        ]
        return (0...128).map { index in
            let t = Double(index) / 128
            let offset = t * Double(stops.count - 1)
            let i = min(Int(offset), stops.count - 2)
            let rgb = (stops[i] + (stops[i + 1] - stops[i]) * (offset - Double(i))) / 255
            return CGColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1 - t * t)
        }
    }()
}
