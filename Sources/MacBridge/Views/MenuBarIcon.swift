import AppKit
import MacBridgeCore

/// Ikona v menu baru: SF Symbol stavu + volitelná tečka v pravém horním rohu (dostupná aktualizace).
/// Template obrázek – barvu přizpůsobí systém (světlý/tmavý menu bar).
enum MenuBarIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(_ indicator: ControlIndicator, badge: Bool) -> NSImage {
        let symbol = indicator.symbolName
        let key = "\(symbol)|\(badge)"
        if let cached = cache[key] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: "MacBridge")?
            .withSymbolConfiguration(config) ?? NSImage()
        let size = NSSize(width: max(base.size.width, 16) + (badge ? 4 : 0), height: max(base.size.height, 16))
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: NSRect(x: 0, y: (rect.height - base.size.height) / 2, width: base.size.width, height: base.size.height))
            if badge {
                let d: CGFloat = 6
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = indicator.czechDescription + (badge ? ", dostupná aktualizace" : "")
        cache[key] = image
        return image
    }
}
