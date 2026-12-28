import BackfetchCore
import Testing

@testable import Backfetch

@MainActor
struct DogTests {
    @Test func everyDrawingCanBeRead() {
        let frames =
            Situation.Dog.allCases.flatMap { old in
                Situation.Dog.allCases.flatMap { DogShow.change(from: old, to: $0) }
                    + DogShow.scene(for: old)
            }
        for part in frames.flatMap(\.pose.body) {
            switch part {
            case .line(_, let text), .area(let text, _):
                #expect(VectorPath.path(text) != nil, "\(text)")
            }
        }
        for text in [DogPose.face, DogPose.sniffingFace, DogPose.nose, DogPose.earOutline] {
            #expect(VectorPath.path(text) != nil)
        }
        #expect(DogPose.face != DogPose.sniffingFace)
        #expect(VectorPath.path("M1 2H3") == nil)
        #expect(VectorPath.path("L1 2") == nil)
    }

    @Test(arguments: Situation.Dog.allCases)
    func aSceneIsShortAndEndsNearTheStill(dog: Situation.Dog) {
        let length = DogShow.scene(for: dog).map(\.milliseconds).reduce(0, +)
        #expect(length <= 5000)
        #expect((length == 0) == (dog == .asleep))
    }

    @Test func withReduceMotionOnlyTheStillIsShown() async throws {
        var count = 0
        let player = DogPlayer(reducesMotion: { true }, show: { _ in count += 1 })
        player.play(.asleep)
        try await Task.sleep(for: .milliseconds(50))
        player.play(.backingUp)
        player.play(.backingUp)
        try await Task.sleep(for: .milliseconds(50))
        #expect(count == 2)
    }
}
