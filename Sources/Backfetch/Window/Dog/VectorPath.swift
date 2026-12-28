import CoreGraphics
import Foundation

/// Reads outlines in the notation of SVG, as far as our drawings use it: M, L, C, Q and Z in upper case.
enum VectorPath {
    /// Nil if the text contains anything else. A test reads all our drawings.
    static func path(_ text: String) -> CGPath? {
        let path = CGMutablePath()
        let scanner = Scanner(string: text)
        func points(_ count: Int) -> [CGPoint]? {
            var points: [CGPoint] = []
            while points.count < count {
                guard let x = scanner.scanDouble(), let y = scanner.scanDouble() else { return nil }
                points.append(CGPoint(x: x, y: y))
            }
            return points
        }
        while !scanner.isAtEnd {
            switch scanner.scanCharacter() {
            case "M":
                guard let point = points(1) else { return nil }
                path.move(to: point[0])
            case "L" where !path.isEmpty:
                guard let point = points(1) else { return nil }
                path.addLine(to: point[0])
            case "Q" where !path.isEmpty:
                guard let point = points(2) else { return nil }
                path.addQuadCurve(to: point[1], control: point[0])
            case "C" where !path.isEmpty:
                guard let point = points(3) else { return nil }
                path.addCurve(to: point[2], control1: point[0], control2: point[1])
            case "Z" where !path.isEmpty: path.closeSubpath()
            default: return nil
            }
        }
        return path
    }
}
