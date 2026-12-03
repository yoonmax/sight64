@preconcurrency import AVFoundation
import SwiftUI
import Sight64Core

/// Live AVFoundation preview (aspect-fit so overlays map 1:1 onto the frame).
#if os(iOS)
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
#else
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        v.layer = layer
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif

/// Camera feed + detected board outline, 8×8 grid, corners and confidence.
/// In edit mode the four corners can be dragged to correct detection.
struct CameraStageView: View {
    @Bindable var session: SessionController
    @Binding var editingCorners: Bool
    @State private var draftCorners: [CGPoint]?
    @State private var lastFrame: CGImage?

    var body: some View {
        GeometryReader { geo in
            let frameSize = session.snapshot?.frameSize ?? CGSize(width: 16, height: 9)
            let fit = fittedRect(frame: frameSize, in: geo.size)
            ZStack {
                Color.black
                content
                    .frame(width: geo.size.width, height: geo.size.height)
                overlay(fit: fit, frameSize: frameSize)
                if editingCorners { cornerHandles(fit: fit, frameSize: frameSize) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .onChange(of: session.snapshot?.sequenceNumber) {
            if let img = session.snapshot?.frameImage { lastFrame = img }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera view")
        .accessibilityValue(session.trackingState.userMessage)
    }

    @ViewBuilder
    private var content: some View {
        if let cam = session.currentSource as? IPhoneCameraSource {
            CameraPreview(session: cam.captureSession)
        } else if let img = lastFrame ?? session.snapshot?.frameImage {
            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
        } else {
            VStack(spacing: 10) {
                Image(systemName: session.sourceKind?.systemImage ?? "camera").font(.system(size: 34, weight: .light))
                Text(session.sourceState.label).font(.callout)
            }
            .foregroundStyle(.secondary)
        }
    }

    private func fittedRect(frame: CGSize, in container: CGSize) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        let s = min(container.width / frame.width, container.height / frame.height)
        let w = frame.width * s, h = frame.height * s
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }

    private func toView(_ p: Point2, fit: CGRect, frameSize: CGSize) -> CGPoint {
        CGPoint(x: fit.minX + p.x / frameSize.width * fit.width, y: fit.minY + p.y / frameSize.height * fit.height)
    }

    private func toFrame(_ p: CGPoint, fit: CGRect, frameSize: CGSize) -> Point2 {
        Point2((p.x - fit.minX) / fit.width * frameSize.width, (p.y - fit.minY) / fit.height * frameSize.height)
    }

    @ViewBuilder
    private func overlay(fit: CGRect, frameSize: CGSize) -> some View {
        if let corners = session.snapshot?.corners, let h = corners.boardToImage, !editingCorners {
            let conf = session.snapshot?.detection?.confidence ?? 0
            Canvas { ctx, _ in
                var grid = Path()
                for k in 0...8 {
                    let a = toView(h.apply(Point2(Double(k), 0)), fit: fit, frameSize: frameSize)
                    let b = toView(h.apply(Point2(Double(k), 8)), fit: fit, frameSize: frameSize)
                    let c = toView(h.apply(Point2(0, Double(k))), fit: fit, frameSize: frameSize)
                    let d = toView(h.apply(Point2(8, Double(k))), fit: fit, frameSize: frameSize)
                    grid.move(to: a); grid.addLine(to: b)
                    grid.move(to: c); grid.addLine(to: d)
                }
                ctx.stroke(grid, with: .color(Theme.accent.opacity(0.45)), lineWidth: 1)
                var outline = Path()
                let pts = corners.points.map { toView($0, fit: fit, frameSize: frameSize) }
                outline.addLines(pts + [pts[0]])
                ctx.stroke(outline, with: .color(session.trackingState.tint), lineWidth: 2.5)
                for p in pts {
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(.white))
                }
                // Suggested move on the physical board, when the orientation is known.
                if let rec = session.visibleRecommendation, let o = session.orientation {
                    let a = o.cell(of: rec.move.from), b = o.cell(of: rec.move.to)
                    let pa = toView(h.apply(Point2(Double(a.column) + 0.5, Double(a.row) + 0.5)), fit: fit, frameSize: frameSize)
                    let pb = toView(h.apply(Point2(Double(b.column) + 0.5, Double(b.row) + 0.5)), fit: fit, frameSize: frameSize)
                    let cellSize = hypot(pb.x - pa.x, pb.y - pa.y) / max(1, hypot(Double(b.column - a.column), Double(b.row - a.row)))
                    ctx.fill(MoveArrow(from: pa, to: pb, width: max(4, cellSize * 0.16)).path(in: .zero), with: .color(Theme.accent.opacity(0.9)))
                }
            }
            .allowsHitTesting(false)
            VStack {
                HStack {
                    Spacer()
                    Text("Board \(Int(conf * 100))%")
                        .font(Theme.monoDigits(12))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(10)
                        .accessibilityLabel("Board detection confidence \(Int(conf * 100)) percent")
                }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func cornerHandles(fit: CGRect, frameSize: CGSize) -> some View {
        let initial = draftCorners ?? (session.snapshot?.corners?.points.map { toView($0, fit: fit, frameSize: frameSize) }
            ?? [CGPoint(x: fit.minX + fit.width * 0.2, y: fit.minY + fit.height * 0.2),
                CGPoint(x: fit.maxX - fit.width * 0.2, y: fit.minY + fit.height * 0.2),
                CGPoint(x: fit.maxX - fit.width * 0.2, y: fit.maxY - fit.height * 0.2),
                CGPoint(x: fit.minX + fit.width * 0.2, y: fit.maxY - fit.height * 0.2)])
        ZStack {
            Path { p in p.addLines(initial + [initial[0]]) }
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            ForEach(0..<4, id: \.self) { i in
                Circle()
                    .fill(Theme.accent)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .frame(width: 30, height: 30)
                    .frame(width: 54, height: 54)
                    .contentShape(Circle())
                    .position(initial[i])
                    .gesture(DragGesture().onChanged { v in
                        var c = initial
                        c[i] = v.location
                        draftCorners = c
                    })
                    .accessibilityLabel(["Top left", "Top right", "Bottom right", "Bottom left"][i] + " corner")
            }
            VStack {
                Spacer()
                HStack {
                    Button("Cancel") { draftCorners = nil; editingCorners = false }
                        .buttonStyle(PrimaryButtonStyle(prominent: false))
                    Button("Use corners") {
                        let pts = initial.map { toFrame($0, fit: fit, frameSize: frameSize) }
                        if let corners = BoardCorners(unordered: pts) {
                            Task { await session.setManualCorners(corners) }
                        }
                        draftCorners = nil
                        editingCorners = false
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                .padding(12)
            }
        }
        .onAppear { draftCorners = initial }
    }
}
