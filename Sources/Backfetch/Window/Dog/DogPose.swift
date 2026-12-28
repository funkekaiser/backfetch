import AppKit

/// One picture of the dog in the menu bar: 28 x 18 points, one colour, y pointing down.
struct DogPose: Equatable {
    /// A part of the picture.
    enum Part: Equatable {
        /// A line with round ends, with its width.
        case line(Double, String)
        /// A filled outline, made thicker by a line of this width.
        case area(String, line: Double = 0)
    }

    enum Eye { case open, closed }

    /// Everything but the head.
    var body: [Part]
    /// Where the head is.
    var head: CGPoint
    /// How far the head is turned, in degrees.
    var turn = 0.0
    /// How far the ear is turned, in degrees.
    var ear: Double
    var eye = Eye.open
    var hasFile = false
    /// With the nose on the ground, the neck is shorter.
    var isSniffing = false

    /// The height of the ground. A head that lies on it is cut off there.
    private static let ground = 17.0
    /// The size of the picture.
    static let size = NSSize(width: 28, height: 18)

    /// For the menu bar and for windows, which give it their own colour.
    var image: NSImage {
        let image = NSImage(size: Self.size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context, color: .black)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Draws it 28 points wide.
    func draw(in context: CGContext, color: CGColor) {
        // Gaps are cut out of what is drawn already. In a layer, that leaves the background alone.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setFillColor(color)
        context.setStrokeColor(color)

        context.saveGState()
        if head.y > Self.ground - 2 {
            context.clip(to: CGRect(x: -2, y: -4, width: 34, height: Self.ground + 4))
        }
        for part in body { Self.draw(part, in: context) }
        placeHead(context)
        Self.draw(.area(isSniffing ? Self.sniffingFace : Self.face), in: context)
        Self.draw(.line(2.1, Self.nose), in: context)
        context.restoreGState()

        context.saveGState()
        placeHead(context)
        context.setBlendMode(.clear)
        drawEar(in: context, edge: 1.9)
        switch eye {
        case .open: Self.draw(.line(1.8, "M4.8 -3.2L4.8 -3.2"), in: context)
        case .closed: Self.draw(.line(1, "M3.9 -3C4.5 -2.2 5.5 -2.2 6.1 -3"), in: context)
        }
        if hasFile { drawFile(in: context, edge: 2) }
        context.setBlendMode(.normal)
        drawEar(in: context, edge: 0)
        if hasFile { drawFile(in: context, edge: 0) }
        context.restoreGState()
        context.endTransparencyLayer()
    }

    private func placeHead(_ context: CGContext) {
        context.translateBy(x: head.x, y: head.y)
        context.rotate(by: turn * .pi / 180)
    }

    private func drawEar(in context: CGContext, edge: Double) {
        context.saveGState()
        context.translateBy(x: 0.5, y: -4.5)
        context.rotate(by: ear * .pi / 180)
        context.translateBy(x: -0.5, y: 4.5)
        Self.draw(.area(Self.earOutline, line: edge), in: context)
        context.restoreGState()
    }

    private func drawFile(in context: CGContext, edge: Double) {
        context.saveGState()
        context.translateBy(x: 8, y: 0)
        context.rotate(by: -5 * .pi / 180)
        context.translateBy(x: -8, y: 0)
        context.addPath(
            CGPath(
                roundedRect: CGRect(x: 5.3, y: 0.2, width: 6, height: 7), cornerWidth: 0.9,
                cornerHeight: 0.9, transform: nil))
        context.setLineWidth(edge)
        context.drawPath(using: edge > 0 ? .fillStroke : .fill)
        context.restoreGState()
    }

    private static func draw(_ part: Part, in context: CGContext) {
        let (text, width, isArea) =
            switch part {
            case .line(let width, let text): (text, width, false)
            case .area(let text, let width): (text, width, true)
            }
        guard let path = VectorPath.path(text) else { return }
        context.addPath(path)
        context.setLineWidth(width)
        context.drawPath(using: isArea ? (width > 0 ? .fillStroke : .fill) : .stroke)
    }

    // The head, relative to where it is.
    static let face =
        "M-1.7 .6C-1.9 -4 .1 -6.3 2.7 -6.3C4.6 -6.3 5.7 -5.3 6.2 -4.1L8.7 -3.6C9.7 -3.3 10 -2.6 10 -1.7"
        + "C10 -.2 9 .7 7.6 .7L4.2 .7C2.6 .7 1.7 2 1.4 3.6Z"
    static let sniffingFace = face.replacingOccurrences(of: "1.4 3.6Z", with: "1.4 2.2Z")
    static let nose = "M9.5 -3L9.5 -3"
    static let earOutline =
        "M.7 -5C-1.5 -5.3 -2.7 -3.1 -2.5 -.8C-2.3 1.3 -1.5 2.4 -.2 2.4C1.2 2.4 1.9 .7 2.1 -1.3"
        + "C2.3 -3.4 2.1 -4.8 .7 -5Z"
}
