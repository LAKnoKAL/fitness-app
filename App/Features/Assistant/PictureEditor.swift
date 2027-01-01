import SwiftUI
import TrackerDomain

/// A picture at full size, to compare with what was read, and to turn, crop or cover parts of it.
struct PictureEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let picture: Picture
    let onRemove: (() -> Void)?
    let onChanged: () -> Void
    @State private var tool = Tool.none
    @State private var area: NormalizedRect?
    @State private var covered: [NormalizedRect] = []
    @State private var isWorking = false

    private enum Tool { case none, crop, cover }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                Rule()
                controls.padding(Space.l)
            }
            .background(Theme.paper)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tool == .none ? tr("common.close") : tr("common.cancel")) { tool == .none ? dismiss() : reset() }
                        .accessibilityIdentifier("picture.close")
                }
                if tool != .none {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(tr("common.apply")) { Task { await applyTool() } }
                            .confirms(when: !isWorking && (tool == .crop ? area != nil : !covered.isEmpty))
                            .accessibilityIdentifier("picture.apply")
                    }
                }
            }
        }
    }

    private var title: String {
        switch tool {
        case .none: tr("picture.title")
        case .crop: tr("picture.crop")
        case .cover: tr("picture.cover")
        }
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let frame = fitted(in: proxy.size)
            ZStack(alignment: .topLeading) {
                if tool == .none {
                    ZoomablePicture(image: picture.image)
                } else {
                    Image(uiImage: picture.image).resizable().frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .accessibilityHidden(true)
                    if tool == .crop, let area { cropFrame(area, in: frame) }
                    if tool == .cover { covers(in: frame) }
                }
            }
            .contentShape(.rect)
            .gesture(tool == .none ? nil : drawing(in: frame))
        }
        .clipped()
    }

    private func fitted(in size: CGSize) -> CGRect {
        let picture = picture.image.size
        guard picture.width > 0, picture.height > 0 else { return .zero }
        let scale = min((size.width - 2 * Space.l) / picture.width, (size.height - 2 * Space.l) / picture.height)
        let width = picture.width * scale, height = picture.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func place(_ area: NormalizedRect, in frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + area.x * frame.width, y: frame.minY + area.y * frame.height, width: area.width * frame.width,
            height: area.height * frame.height
        )
    }

    private func cropFrame(_ area: NormalizedRect, in frame: CGRect) -> some View {
        let rect = place(area, in: frame)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(frame)
                path.addRect(rect)
            }
            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
            Rectangle().strokeBorder(Theme.accent, lineWidth: 3).frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
            ForEach(Edge.allCases, id: \.self) { edge in edgeControl(edge, of: rect) }
        }
        .allowsHitTesting(false)
    }

    /// Lines the phone found can be covered with one tap. Anything else is covered by drawing over it.
    private func covers(in frame: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array((picture.reading?.lines ?? []).enumerated()), id: \.offset) { _, line in
                let rect = place(line.box, in: frame).insetBy(dx: -4, dy: -4), isCovered = covered.contains(line.box)
                Button { toggle(line.box) } label: {
                    Rectangle().fill(isCovered ? Color.black : Theme.accent.opacity(0.16))
                        .overlay { Rectangle().strokeBorder(Theme.accent, lineWidth: isCovered ? 0 : 1) }
                }
                .buttonStyle(.plain)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .accessibilityLabel(line.text)
                .accessibilityAddTraits(isCovered ? .isSelected : [])
                .accessibilityHint(tr("picture.coverHint"))
            }
            ForEach(Array(covered.enumerated()), id: \.offset) { _, area in
                let rect = place(area, in: frame)
                Rectangle().fill(.black).frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    private func toggle(_ box: NormalizedRect) {
        if let index = covered.firstIndex(of: box) { covered.remove(at: index) } else { covered.append(box) }
    }

    private func drawing(in frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { area = normalized($0.startLocation, $0.location, in: frame) }
            .onEnded { value in
                let drawn = normalized(value.startLocation, value.location, in: frame)
                if tool == .cover {
                    if let drawn { covered.append(drawn) }
                    area = nil
                } else {
                    area = drawn
                }
            }
    }

    private func normalized(_ start: CGPoint, _ end: CGPoint, in frame: CGRect) -> NormalizedRect? {
        func part(_ value: CGFloat, _ origin: CGFloat, _ length: CGFloat) -> Double {
            length > 0 ? min(max((value - origin) / length, 0), 1) : 0
        }
        let left = part(min(start.x, end.x), frame.minX, frame.width), right = part(max(start.x, end.x), frame.minX, frame.width)
        let top = part(min(start.y, end.y), frame.minY, frame.height), bottom = part(max(start.y, end.y), frame.minY, frame.height)
        guard right - left > 0.03, bottom - top > 0.02 else { return nil }
        return NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    // MARK: Tools

    @ViewBuilder private var controls: some View {
        switch tool {
        case .none:
            VStack(alignment: .leading, spacing: Space.s) {
                FlowLayout(spacing: Space.s) {
                    Button(tr("picture.turn")) { Task { await change([.turnRight]) } }.accessibilityIdentifier("picture.turn")
                    Button(tr("picture.crop")) { begin(.crop) }.accessibilityIdentifier("picture.crop")
                    Button(tr("picture.cover")) { begin(.cover) }.accessibilityIdentifier("picture.cover")
                }
                .compactActionStyle()
                .disabled(isWorking)
                if let onRemove {
                    Button(tr("picture.remove"), role: .destructive) {
                        dismiss()
                        onRemove()
                    }
                    .rowActionStyle()
                    .accessibilityIdentifier("picture.remove")
                }
            }
        case .crop: FootNote(tr("picture.cropNote"))
        case .cover: FootNote(tr("picture.coverNote"))
        }
    }

    /// The frame is drawn with a finger. With VoiceOver each edge is an element of its own that moves up and down.
    private func edgeControl(_ edge: Edge, of rect: CGRect) -> some View {
        let isSide = edge == .leading || edge == .trailing
        return Color.clear
            .frame(width: isSide ? 44 : rect.width, height: isSide ? rect.height : 44)
            .offset(
                x: edge == .trailing ? rect.maxX - 22 : edge == .leading ? rect.minX - 22 : rect.minX,
                y: edge == .bottom ? rect.maxY - 22 : edge == .top ? rect.minY - 22 : rect.minY
            )
            .accessibilityElement()
            .accessibilityLabel(tr("picture.edge.\(edge)"))
            .accessibilityValue(app.display.percent(Rational(Int((position(of: edge) * 100).rounded())) / 100))
            .accessibilityAdjustableAction { direction in move(edge, by: direction == .increment ? 0.05 : -0.05) }
    }

    /// Distance from the left or top side of the picture, 0 to 1.
    private func position(of edge: Edge) -> Double {
        guard let area else { return 0 }
        return switch edge {
        case .leading: area.x
        case .trailing: area.x + area.width
        case .top: area.y
        case .bottom: area.y + area.height
        }
    }

    private func move(_ edge: Edge, by step: Double) {
        guard let area else { return }
        var left = area.x, right = area.x + area.width, top = area.y, bottom = area.y + area.height
        switch edge {
        case .leading: left = min(max(left + step, 0), right - 0.05)
        case .trailing: right = max(min(right + step, 1), left + 0.05)
        case .top: top = min(max(top + step, 0), bottom - 0.05)
        case .bottom: bottom = max(min(bottom + step, 1), top + 0.05)
        }
        self.area = NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private func begin(_ next: Tool) {
        tool = next
        // Starts with most of the picture, so the button works without drawing first.
        area = next == .crop ? NormalizedRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84) : nil
        covered = []
    }

    private func reset() {
        tool = .none
        area = nil
        covered = []
    }

    private func applyTool() async {
        switch tool {
        case .none: return
        case .crop: if let area { await change([.crop(area)]) }
        case .cover: await change([.hide(covered)])
        }
        reset()
    }

    private func change(_ edits: [Picture.Edit]) async {
        isWorking = true
        await picture.apply(edits)
        isWorking = false
        onChanged()
    }
}

/// Pinch and drag to read small print.
private struct ZoomablePicture: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = CenteringScrollView()
        scroll.imageView.image = image
        scroll.imageView.isAccessibilityElement = true
        scroll.imageView.accessibilityLabel = tr("picture.title")
        scroll.delegate = scroll
        scroll.maximumZoomScale = 6
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.addSubview(scroll.imageView)
        return scroll
    }

    func updateUIView(_ view: UIScrollView, context: Context) {
        guard let scroll = view as? CenteringScrollView, scroll.imageView.image !== image else { return }
        scroll.imageView.image = image
        scroll.fit()
    }

    private final class CenteringScrollView: UIScrollView, UIScrollViewDelegate {
        let imageView = UIImageView()
        private var fittedSize = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != fittedSize { fit() }
            let spare = CGSize(width: bounds.width - contentSize.width, height: bounds.height - contentSize.height)
            contentInset = UIEdgeInsets(top: max(spare.height / 2, 0), left: max(spare.width / 2, 0), bottom: 0, right: 0)
        }

        func fit() {
            guard let size = imageView.image?.size, size.width > 0, size.height > 0, bounds.width > 0 else { return }
            fittedSize = bounds.size
            zoomScale = 1
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            imageView.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
            contentSize = imageView.frame.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { setNeedsLayout() }
    }
}
