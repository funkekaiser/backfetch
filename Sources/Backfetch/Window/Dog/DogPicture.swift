import SwiftUI

/// The dog as in the menu bar, larger.
struct DogPicture: View {
    var pose: DogPose
    var width: Double
    var color = Palette.accent

    var body: some View {
        Canvas { context, size in
            let color = color.resolve(in: context.environment).cgColor
            // Drawn anew for every size, because an enlarged small picture would be blurred.
            context.withCGContext { cgContext in
                let scale = size.width / DogPose.size.width
                cgContext.scaleBy(x: scale, y: scale)
                pose.draw(in: cgContext, color: color)
            }
        }
        .frame(width: width, height: width * DogPose.size.height / DogPose.size.width)
        .accessibilityHidden(true)
    }
}
