import SwiftUI

/// The app icon: a dog with a file in its mouth. `make icon` turns it into the icon of the app.
struct AppIcon: View {
    var size: Double

    /// The drawing is 64 points wide.
    private static let width = 64.0

    var body: some View {
        Canvas { context, size in
            let scale = size.width / Self.width
            context.scaleBy(x: scale, y: scale)
            let square = CGRect(x: 0, y: 0, width: Self.width, height: Self.width)
            context.clip(to: Path(roundedRect: square, cornerRadius: 14.4, style: .continuous))
            context.fill(Path(square), with: .color(Palette.iconBackground))
            context.translateBy(x: -2.6, y: -2.2)
            context.scaleBy(x: 1.07, y: 1.07)

            // Body and head.
            fill("M-6 66C-4 50 5 38 15 31L36 35C36 42 40 50 47 66Z", Palette.fur, in: context)
            fill(
                "M14 27C14 18 20 12 28 12C34 12 38 15 40 20L51 23C54 24 55 26 55 29C55 34 52 37 47 37"
                    + "L33 37C22 38 14 36 14 27Z", Palette.fur, in: context)
            // Mouth, file, tooth, and the upper lip in front of them.
            fill(
                "M29.6 30.8C32 32.7 35.5 33.5 41 33.1L41 36L36 36C33 35.9 30.6 34 29.6 30.8Z",
                Palette.iconBackground, in: context)
            var file = context
            file.translateBy(x: 45, y: 36.9)
            file.rotate(by: .degrees(-5))
            file.translateBy(x: -45, y: -36)
            fill(
                "M36.5 31L55 31C56.38 31 57.5 32.12 57.5 33.5L57.5 48.5L51.5 55L36.5 55"
                    + "C35.12 55 34 53.88 34 52.5L34 33.5C34 32.12 35.12 31 36.5 31Z", Palette.file,
                in: file)
            fill(
                "M57.5 48.5L51.5 55L51.5 50C51.5 49.17 52.17 48.5 53 48.5Z", Palette.paper, in: file
            )
            file.stroke(
                path("M39 41.5L52.5 41.5M39 47L47.5 47"), with: .color(Palette.iconBackground),
                style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            fill(
                "M44.6 34.46L48.4 34.46C48.4 37.5 48.02 38.36 46.5 38.36C44.98 38.36 44.6 37.5 44.6 34.46Z",
                .white, in: context)
            fill(
                "M29.6 30.8C32.6 33.7 38.5 35.6 44.9 35.6C49.3 35.6 52.8 33.8 54.3 31.2"
                    + "C54.8 30.5 55 29.8 55 29C55 26 54 24 51 23L40 20L30 22Z", Palette.fur,
                in: context)
            // Ear, eye and nose.
            fill(
                "M22 14C14 13 9 20 9 29C9 36 12 41 16 41C21 41 23 35 24 28C25 22 26 16 22 14Z",
                Palette.ear, in: context)
            let ink = GraphicsContext.Shading.color(Palette.ink)
            context.fill(
                Path(ellipseIn: CGRect(x: 31.05, y: 20.05, width: 3.9, height: 3.9)), with: ink)
            context.fill(
                Path(ellipseIn: CGRect(x: 49.4, y: 22.4, width: 7.2, height: 6.2)), with: ink)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func path(_ text: String) -> Path { VectorPath.path(text).map(Path.init) ?? Path() }

    private func fill(_ text: String, _ color: Color, in context: GraphicsContext) {
        context.fill(path(text), with: .color(color))
    }
}
