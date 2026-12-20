import MacBridgeCore
import SwiftUI

/// Grafické uspořádání: přetáhněte obdélník přijímače k libovolné straně ovladače.
/// Změna se uplatní okamžitě (i během spojení) a uloží se.
struct ArrangementView: View {
    @EnvironmentObject var model: AppModel
    // Pozn.: místo @State (v novém SDK makro, jehož plugin Command Line Tools neobsahují) držíme stav tažení v objektu.
    @StateObject private var drag = DragState()
    private var dragPreview: Placement? {
        get { drag.preview }
        nonmutating set { drag.preview = newValue }
    }
    private var dragStartOrigin: CGPoint? {
        get { drag.startOrigin }
        nonmutating set { drag.startOrigin = newValue }
    }

    private var localSize: CGSize { model.localBounds.size }
    private var remoteSize: CGSize { model.remoteSizeForPreview }
    private var shown: Placement { dragPreview ?? model.placement }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.role == .receiver {
                Text("Uspořádání se nastavuje na ovladači. Tento přijímač hlásí své displeje automaticky.")
                    .foregroundStyle(.secondary)
            }
            canvas
                .frame(minHeight: 280)
                .disabled(model.role == .receiver)
            controls.disabled(model.role == .receiver)
            Text(model.remoteRect == nil
                 ? "Rozměr přijímače zatím není známý (náhled používá \(Int(remoteSize.width))×\(Int(remoteSize.height)) b)."
                 : "Přijímač „\(model.remoteName ?? "")“: \(Int(remoteSize.width))×\(Int(remoteSize.height)) b · Tento Mac: \(Int(localSize.width))×\(Int(localSize.height)) b")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }

    private var canvas: some View {
        GeometryReader { geo in
            let scale = fitScale(in: geo.size)
            let origin = CGPoint(x: geo.size.width / 2 - localSize.width * scale / 2,
                                 y: geo.size.height / 2 - localSize.height * scale / 2)
            let rv = shown.remoteVirtualRect(local: CGRect(origin: .zero, size: localSize), remoteSize: remoteSize)
            ZStack(alignment: .topLeading) {
                screen("Tento Mac", color: .blue, size: CGSize(width: localSize.width * scale, height: localSize.height * scale))
                    .offset(x: origin.x, y: origin.y)
                screen(model.remoteName ?? "Přijímač", color: .green,
                       size: CGSize(width: remoteSize.width * scale, height: remoteSize.height * scale))
                    .offset(x: origin.x + rv.minX * scale, y: origin.y + rv.minY * scale)
                    .gesture(DragGesture()
                        .onChanged { value in
                            let start = dragStartOrigin ?? rv.origin
                            if dragStartOrigin == nil { dragStartOrigin = start }
                            let dragged = CGPoint(x: start.x + value.translation.width / scale,
                                                  y: start.y + value.translation.height / scale)
                            dragPreview = Placement.snapped(local: localSize, remote: remoteSize, draggedOrigin: dragged)
                        }
                        .onEnded { _ in
                            if let p = dragPreview { model.updatePlacement(p) }
                            dragPreview = nil
                            dragStartOrigin = nil
                        })
            }
        }
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func screen(_ title: String, color: Color, size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(color.opacity(0.25))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(color, lineWidth: 2))
            .overlay(Text(title).font(.caption.bold()).padding(4), alignment: .center)
            .frame(width: max(size.width, 10), height: max(size.height, 10))
    }

    private func fitScale(in avail: CGSize) -> CGFloat {
        // Prostor pro přijímač na libovolné straně.
        let w = localSize.width + 2 * remoteSize.width
        let h = localSize.height + 2 * remoteSize.height
        guard w > 0, h > 0 else { return 0.05 }
        return min((avail.width - 20) / w, (avail.height - 20) / h)
    }

    private var controls: some View {
        let range = Placement.offsetRange(side: model.placement.side, local: localSize, remote: remoteSize)
        return VStack(alignment: .leading) {
            Picker("Přijímač je", selection: Binding(
                get: { model.placement.side },
                set: { model.updatePlacement(Placement(side: $0, offset: 0)) })) {
                Text("Vlevo").tag(ScreenSide.left)
                Text("Vpravo").tag(ScreenSide.right)
                Text("Nahoře").tag(ScreenSide.above)
                Text("Dole").tag(ScreenSide.below)
            }
            .pickerStyle(.segmented)
            HStack {
                Text("Posun podél hrany")
                Slider(value: Binding(
                    get: { model.placement.offset },
                    set: { model.updatePlacement(Placement(side: model.placement.side, offset: $0.rounded())) }),
                       in: range)
                Text("\(Int(model.placement.offset)) b").monospacedDigit().frame(width: 70, alignment: .trailing)
                Button("Na střed") {
                    let along = model.placement.side.isHorizontalNeighbour
                        ? (localSize.height - remoteSize.height) / 2 : (localSize.width - remoteSize.width) / 2
                    model.updatePlacement(Placement(side: model.placement.side, offset: Double(along).rounded()))
                }
            }
        }
    }
}

final class DragState: ObservableObject {
    @Published var preview: Placement?
    @Published var startOrigin: CGPoint?
}
