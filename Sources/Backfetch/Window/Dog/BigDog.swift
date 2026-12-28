import SwiftUI

/// The dog at the side of a window. It has brought a locked file, or not.
struct BigDog: View {
    var hasFile = true
    var width = 220.0

    /// The part of the drawing that is shown.
    private static let area = CGRect(x: -60, y: 6, width: 128, height: 76)

    var body: some View {
        Canvas { context, size in
            let scale = size.width / Self.area.width
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -Self.area.minX, y: -Self.area.minY)

            // The two legs behind, tail, and trunk with its shade.
            drawHindLeg(at: -21, Palette.ear, in: context)
            drawFrontLeg(at: 19, Palette.ear, in: context)
            context.stroke("M-37 47C-46 45 -51 38 -50 29", Palette.fur, width: 7)
            context.fill(
                "M31 32C37 42 37 56 29 62C20 67 6 64 -8 63C-17 62.5 -24 67 -32 65C-43 61 -45 47 -36 41"
                    + "C-26 35 0 41 14 28Z", Palette.fur)
            context.fill(
                "M34.3 50C33.5 56 32 60 29 62C20 67 6 64 -8 63C-17 62.5 -24 67 -32 65"
                    + "C-36 63.5 -39 60.5 -40.5 57C-35 61 -26 58.5 -14 58C6 57.5 26 62 34.3 50Z",
                Palette.furShade)
            drawHindLeg(at: -30, Palette.fur, in: context)
            drawFrontLeg(at: 11, Palette.fur, in: context)

            // Shade below the head, head and mouth.
            context.fill("M15 34C19 45 33 46 37 36Z", Palette.furShade)
            context.fill(
                "M14 27C14 18 20 12 28 12C34 12 38 15 40 20L51 23C54 24 55 26 55 29C55 34 52 37 47 37L33 37"
                    + "C22 38 14 36 14 27Z", Palette.fur)
            context.fill(
                "M29.6 30.8C31.5 33 36 35 42 35.4L42 36.8L36 36.8C33 36.3 30.6 34.3 29.6 30.8Z",
                Palette.panel)
            if hasFile { drawFile(in: context) }
            // Tooth and upper lip in front of the file, eye, nose and ear.
            context.fill(
                "M44.6 34.56L48.4 34.56C48.4 37.6 48.02 38.46 46.5 38.46C44.98 38.46 44.6 37.6 44.6 34.56Z",
                Palette.onPanel)
            context.fill(
                "M29.6 30.8C32.6 33.7 38.5 35.6 44.9 35.6C49.3 35.6 52.8 33.8 54.3 31.2"
                    + "C54.8 30.5 55 29.8 55 29C55 26 54 24 51 23L40 20L30 22Z", Palette.fur)
            context.fill(
                Path(ellipseIn: CGRect(x: 31.05, y: 20.05, width: 3.9, height: 3.9)),
                with: .style(Palette.ink))
            context.fill(
                Path(ellipseIn: CGRect(x: 49.4, y: 22.4, width: 7.2, height: 6.2)),
                with: .style(Palette.ink))
            context.fill(
                "M22 14C14 13 9 20 9 29C9 36 12 41 16 41C21 41 23 35 24 28C25 22 26 16 22 14Z",
                Palette.ear)
        }
        .frame(width: width, height: width * Self.area.height / Self.area.width)
        .accessibilityHidden(true)
    }

    private func drawHindLeg(
        at x: Double, _ color: Palette.Pair, in context: GraphicsContext
    ) {
        var leg = context
        leg.translateBy(x: x, y: 51.9)
        leg.fill(
            "M-7.5 -3C-7.5 -10 7.5 -10 7.5 -2C7.5 5 4.5 9 4.5 13C4.5 15.49 2.49 17.5 0 17.5"
                + "C-2.49 17.5 -4.5 15.49 -4.5 13C-4.5 9 -7.5 4 -7.5 -3Z", color)
        drawFoot(color, in: leg)
    }

    private func drawFrontLeg(
        at x: Double, _ color: Palette.Pair, in context: GraphicsContext
    ) {
        var leg = context
        leg.translateBy(x: x, y: 51.9)
        leg.stroke("M0 0L0 13", color, width: 9)
        drawFoot(color, in: leg)
    }

    private func drawFoot(_ color: Palette.Pair, in leg: GraphicsContext) {
        leg.stroke("M0 13L0 22", color, width: 9)
        var foot = leg
        foot.translateBy(x: 0, y: 13)
        foot.fill(
            "M-4.5 11L-4.5 12.6C-4.5 14.53 -2.93 16.1 -1 16.1L4.7 16.1C6.69 16.1 8.3 14.49 8.3 12.5"
                + "C8.3 10.51 6.69 8.9 4.7 8.9L4 8.9C3.05 7.05 .94 6.09 -1.08 6.59"
                + "C-3.1 7.09 -4.52 8.92 -4.5 11Z", color)
    }

    private func drawFile(in context: GraphicsContext) {
        var file = context
        file.translateBy(x: 47, y: 33)
        file.rotate(by: .degrees(-4))
        file.translateBy(x: 0.5, y: -2.9)
        file.scaleBy(x: 0.5714, y: 0.5714)
        file.translateBy(x: 0, y: 34.5)
        func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ corner: Double)
            -> Path
        {
            Path(
                roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: corner,
                style: .circular)
        }
        file.fill(box(-29.5, -34.5, 59, 69, 10.5), with: .style(Palette.paper))
        file.fill(box(-27, -32, 54, 64, 8), with: .style(Palette.file))
        file.stroke(
            "M-9 5L-9 -5C-9 -9.97 -4.97 -14 0 -14C4.97 -14 9 -9.97 9 -5L9 5", Palette.lock,
            width: 4.5)
        file.fill(box(-15, -1, 30, 23, 5), with: .style(Palette.lock))
        file.stroke("M0 8.5L0 13", Palette.file, width: 4.5)
    }
}

extension GraphicsContext {
    /// Fills an outline in the notation of ``VectorPath``.
    func fill(_ text: String, _ color: Palette.Pair) {
        fill(outline(text), with: .style(color))
    }

    /// Draws a line with round ends, in the notation of ``VectorPath``.
    func stroke(_ text: String, _ color: Palette.Pair, width: Double) {
        stroke(
            outline(text), with: .style(color),
            style: StrokeStyle(lineWidth: width, lineCap: .round)
        )
    }

    private func outline(_ text: String) -> Path {
        let path = VectorPath.path(text)
        assert(path != nil, "Not a drawing: \(text)")
        return path.map(Path.init) ?? Path()
    }
}
