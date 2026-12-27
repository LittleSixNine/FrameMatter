// The Metal view handles pointer events and shading. The overlay shares its
// edit rectangle, including orientation, so lines remain sharp in points.
import SwiftUI

struct CropOverlay: View {
    @Bindable var session: Session

    var body: some View {
        GeometryReader { proxy in
            let v = session.viewportSnapshot
            let size = session.sourceImageSize
            let g = session.geometry
            if let visit = session.cropVisit, size.width > 1, v.image.width > 1 {
                let r = g.editCropRect(pivot: session.cropPivot, in: size)
                let box = CGRect(x: v.offset.x + r.minX * v.image.width * v.scale,
                                 y: v.offset.y + r.minY * v.image.height * v.scale,
                                 width: r.width * v.image.width * v.scale,
                                 height: r.height * v.image.height * v.scale)
                ZStack {
                    if visit.preview {
                        dateGuide(in: box)
                    } else {
                        Path(box).stroke(Theme.selectionFrame, lineWidth: 1)
                            .shadow(color: .black.opacity(0.5), radius: 1)
                        grid(in: box)
                        if !visit.locked && visit.mode == .frame { grips(in: box) }
                        guideLines(visit, g, size, v)
                    }
                    if let hint = hint(visit) {
                        Text(hint).font(Theme.Font.caption).foregroundStyle(Theme.text)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.72), in: Capsule())
                            .frame(maxWidth: max(1, proxy.size.width - 48))
                            .position(x: proxy.size.width / 2, y: max(22, proxy.size.height - 30))
                    }
                }.frame(width: proxy.size.width, height: proxy.size.height)
            }
        }.allowsHitTesting(false)
    }

    private func hint(_ visit: CropWorkspace) -> String? {
        if let prompt = visit.analysisPrompt { return prompt }
        if visit.edge && visit.gate == nil { return L("Preparing film preview…", zh: "正在准备片边预览…") }
        if let message = visit.message { return message }
        if visit.mode == .guides {
            switch visit.guides.count {
            case 0:
                return L("Trace one edge of a wall, door or window.",
                         zh: "沿墙面、门框或窗框的一条边拖出第一条引导线。")
            case 1:
                return L("Trace a second edge that should be parallel to the first. Choose one well apart from it.",
                         zh: "沿另一条本应与它平行的边画第二条线。两条线尽量离得远一些。")
            case 2:
                return L("If the edges should be parallel, click Apply lines. Add a second pair to correct both directions.",
                         zh: "如果这两条边本应平行，点「按引导线校正」。也可以再画一组，校正另一个方向。")
            case 3:
                return L("Add a fourth line to complete two pairs of parallel edges, then click Apply lines.",
                         zh: "画第四条线，凑齐横竖两组平行边，再点「按引导线校正」。")
            default:
                return L("Click Apply lines to correct perspective, or Clear to start over.",
                         zh: "点「按引导线校正」调整透视，或点「清除」重新画线。")
            }
        }
        if visit.mode == .ruler {
            return L("Drag along the horizon or an upright edge. Release to straighten.",
                     zh: "沿地平线或门框竖边拖出一条线，松开鼠标即可拉直。")
        }
        if visit.preview { return L("Drag to move · Scroll to scale", zh: "拖动照片调整位置 · 滚动或捏合缩放") }
        return nil
    }

    private func grid(in box: CGRect) -> some View {
        Path { p in
            let stops: [Double]
            switch session.cropGrid {
            case .thirds: stops = [1.0 / 3, 2.0 / 3]
            case .golden: stops = [0.381966, 0.618034]
            case .centre: stops = [0.5]
            case .fine: stops = (1..<10).map { Double($0) / 10 }
            case .none: return
            case .diagonals:
                p.move(to: box.origin)
                p.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                p.move(to: CGPoint(x: box.maxX, y: box.minY))
                p.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                return
            }
            for t in stops {
                let x = box.minX + t * box.width, y = box.minY + t * box.height
                p.move(to: CGPoint(x: x, y: box.minY))
                p.addLine(to: CGPoint(x: x, y: box.maxY))
                p.move(to: CGPoint(x: box.minX, y: y))
                p.addLine(to: CGPoint(x: box.maxX, y: y))
            }
        }.stroke(Theme.selectionFrame.opacity(0.56), lineWidth: 0.6)
            .shadow(color: .black.opacity(0.6), radius: 1)
    }

    private func grips(in box: CGRect) -> some View {
        ForEach(CropHandle.allCases.filter { $0 != .body }, id: \.rawValue) { h in
            let pos = h.position
            Rectangle().fill(Theme.selectionFrame)
                .frame(width: h.isCorner ? 11 : (h.movesLeading || h.movesTrailing ? 4 : 22),
                       height: h.isCorner ? 11 : (h.movesLeading || h.movesTrailing ? 22 : 4))
                .shadow(color: .black.opacity(0.5), radius: 1)
                .position(x: box.minX + pos.x * box.width, y: box.minY + pos.y * box.height)
        }
    }

    private func guideLines(_ visit: CropWorkspace, _ g: Geometry, _ size: CGSize, _ v: ViewportState) -> some View {
        func view(_ n: CGPoint) -> CGPoint {
            let e = g.editPoint(forSource: n, pivot: session.cropPivot, imageSize: size)
            return v.viewPoint(atImage: CGPoint(x: e.x * v.image.width, y: e.y * v.image.height))
        }
        return Path { p in
            if visit.mode == .guides {
                let projection = visit.perspective.map(in: size)
                @MainActor func placed(_ n: CGPoint) -> CGPoint {
                    let q = projection.corrected(CGPoint(x: n.x * size.width, y: n.y * size.height))
                    return view(CGPoint(x: q.x / size.width, y: q.y / size.height))
                }
                for guide in visit.guides {
                    p.move(to: placed(guide.from))
                    p.addLine(to: placed(guide.to))
                }
            }
            if let line = session.straightenPreview {
                p.move(to: view(line.from))
                p.addLine(to: view(line.to))
            }
        }.stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
            .shadow(color: .black, radius: 1)
    }

    // In-frame dates are in the exposure, unlike the carrier. Show the
    // approximate space they occupy, without exposing text into the draft.
    @ViewBuilder private func dateGuide(in box: CGRect) -> some View {
        let d = session.params.dateBack
        let edge = session.params.filmEdge
        if !session.noFilm, d.effective(filmEdge: edge), d.effectivePlacement == .frame,
           d.face != .data, !d.printedText.isEmpty, let format = d.cameraFormat(filmEdge: edge),
           !format.printsInMargin {
            let turn = format == .f135Half ? box.width > box.height : box.height > box.width
            let w = turn ? box.height : box.width, h = turn ? box.width : box.height
            let px = max(w, h) / format.gateMM.long
            let right = d.corner == .br || d.corner == .tr
            let bottom = d.corner == .br || d.corner == .bl
            let x = d.marginPercent.map { w * $0 / 200 } ?? d.insetXMM * px
            let y = d.marginPercent.map { h * $0 / 200 } ?? d.insetYMM * px
            Text(d.printedText).font(.system(size: max(3, 1.55 * px * d.size), design: .monospaced))
                .foregroundStyle(.orange).shadow(radius: 1)
                .padding(.horizontal, x).padding(.vertical, y)
                .frame(width: w, height: h, alignment: Alignment(horizontal: right ? .trailing : .leading,
                                                               vertical: bottom ? .bottom : .top))
                .clipped().rotationEffect(.degrees(turn ? 90 : 0))
                .position(x: box.midX, y: box.midY)
        }
    }
}
