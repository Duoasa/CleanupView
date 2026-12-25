import AppKit
import SwiftUI

struct SoftwareSearch: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "搜索名称或标识"
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("搜索应用")
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// Keep copies of small rendered icons only. The list never synchronously
/// requests an icon from Launch Services while scrolling.
private actor SoftwareIcons {
    static let shared = SoftwareIcons()
    private let cache = NSCache<NSURL, CGImage>()

    private init() { cache.countLimit = 96 }

    func icon(for url: URL) -> CGImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let raw = NSWorkspace.shared.icon(forFile: url.path)
            var rect = CGRect(x: 0, y: 0, width: 96, height: 96)
            guard let raster = raw.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let canvas = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            canvas.interpolationQuality = .high
            canvas.draw(raster, in: CGRect(x: 0, y: 0, width: 96, height: 96))
            guard let image = canvas.makeImage() else { return nil }
            cache.setObject(image, forKey: url as NSURL)
            return image
        }
    }
}

struct SoftwareIcon: View {
    let url: URL
    let edge: CGFloat
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: edge, height: edge)
        .accessibilityHidden(true)
        .task(id: url, priority: .utility) {
            let value = await SoftwareIcons.shared.icon(for: url)
            if !Task.isCancelled { image = value }
        }
    }
}
