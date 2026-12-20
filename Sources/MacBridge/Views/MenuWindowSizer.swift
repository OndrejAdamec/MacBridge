import AppKit
import SwiftUI

/// Okno `MenuBarExtra` ve stylu `.window` se po zvětšení obsahu (např. párování) samo
/// nezmenší – obsah pak „plave“ uprostřed vysokého okna. Tento pomocník měří skutečnou
/// výšku obsahu a nastaví výšku okna přesně na ni (horní hrana zůstává u menu baru).
/// Týká se jen okna menu; vstup, nastavení ani jiná okna neovlivňuje.
extension View {
    func menuWindowHugsContent() -> some View {
        fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geo in MenuWindowSizer(contentHeight: geo.size.height) })
    }
}

private struct MenuWindowSizer: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> SizerView { SizerView() }

    func updateNSView(_ view: SizerView, context: Context) {
        view.targetHeight = contentHeight
    }
}

private final class SizerView: NSView {
    var targetHeight: CGFloat = 0 {
        didSet { if targetHeight != oldValue { scheduleResize() } }
    }
    private var pending = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleResize()
    }

    /// Změna velikosti až po dokončení aktuálního průchodu layoutu SwiftUI (bez zacyklení).
    private func scheduleResize() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.resizeWindow()
        }
    }

    private func resizeWindow() {
        guard let window, targetHeight > 1 else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        let height = targetHeight.rounded(.up)
        guard abs(content.height - height) > 0.5 else { return }
        var newContent = content
        newContent.size.height = height
        newContent.origin.y = content.maxY - height   // ukotvit horní hranu (pod ikonou v menu baru)
        window.setFrame(window.frameRect(forContentRect: newContent), display: true, animate: false)
    }
}
