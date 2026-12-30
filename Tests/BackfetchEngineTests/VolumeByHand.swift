import BackfetchCore
import BackfetchTestSupport
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import BackfetchEngine

/// No test, but a way to look at the volume in Finder, with made-up backups: `scripts/try-volume.sh`.
@Suite(.ownThreads) struct VolumeByHand {
    private static let wish = ProcessInfo.processInfo.environment["TRY_VOLUME"]

    @Test(.enabled(if: wish != nil)) func show() async throws {
        let backups = try MadeUpBackups()
        try backups.write("Milk, bread", to: "Desktop/Shopping list.txt")
        try backups.backUp("2026-12-01 17:30:00")
        try backups.write(
            "in the cloud", to: "Library/Mobile Documents/com~apple~CloudDocs/Cloud.txt")
        try backups.write("Milk, bread, apples", to: "Desktop/Shopping list.txt")
        try backups.backUp("2026-12-28 17:30:00", label: "incomplete")
        try backups.write("Colours", to: "Pictures/200 pictures/About.txt")
        for number in 1...200 {
            try drawPicture(number, in: backups.home.appending(path: "Pictures/200 pictures"))
        }
        try backups.write("blue", to: "Documents/Blue folder/Blue.txt")
        let tag = try PropertyListSerialization.data(
            fromPropertyList: ["Blue\n4"], format: .binary, options: 0)
        for item in ["Blue folder", "Blue folder/Blue.txt"] {
            try setAttribute(
                "com.apple.metadata:_kMDItemUserTags", tag,
                on: backups.home.appending(path: "Documents/\(item)"))
        }
        try backups.scratch.writeRandomFile("home/Documents/200 MB", megabytes: 200)
        try backups.backUp("2026-12-29 07:00:00")

        let volume = BackupVolume(
            repository: backups.repository, place: "Try-out", parent: backups.volumes,
            isHidden: Self.wish == "hidden")
        try backups.scratch.write("\(getpid())", to: "pid")
        let folder = try await volume.start()
        print("Mounted for 30 minutes, or until it is ejected: \(folder.path)")
        fflush(stdout)
        let limit = Date.now + 30 * 60
        while volume.state != .stopped, Date.now < limit { try await Task.sleep(for: .seconds(1)) }
        try await volume.stop()
        print("The volume is gone.")
    }

    private func drawPicture(_ number: Int, in folder: URL) throws {
        let context = try #require(
            CGContext(
                data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for x in stride(from: 0, to: 800, by: 8) {
            let colour = CGFloat((x * number) % 800) / 800
            context.setFillColor(red: colour, green: CGFloat(number) / 200, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 8, height: 3 * number))
        }
        let file = folder.appending(path: "Picture \(number).jpg")
        let target = try #require(
            CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(target))
    }
}
