import AppKit
import BackfetchCore

/// What the dog does in each state, and on the way from one to another.
enum DogShow {
    /// The picture when nothing moves, also with "Reduce motion".
    static func still(for dog: Situation.Dog) -> DogPose {
        switch dog {
        case .asleep: .asleep
        case .backingUp: DogPose.running[0]
        case .checking: DogPose.sniffing[0]
        case .needsAttention: .asking
        }
    }

    /// From one state to another. The dog always stands in between.
    static func change(from old: Situation.Dog, to new: Situation.Dog) -> [DogFrame] {
        guard old != new else { return [] }
        let getUp =
            switch old {
            case .asleep: DogPose.wakesUp
            case .backingUp: DogPose.putsDownFile
            case .checking: [] as [DogFrame]
            case .needsAttention: DogPose.standsUp
            }
        let settle =
            switch new {
            case .asleep: DogPose.liesDown
            case .backingUp: DogPose.picksUpFile
            case .checking: [] as [DogFrame]
            case .needsAttention: DogPose.sitsDown
            }
        return getUp + settle
    }

    /// A few seconds of what the dog does in this state. Empty if it only sleeps.
    static func scene(for dog: Situation.Dog) -> [DogFrame] {
        let loop =
            switch dog {
            case .asleep: [] as [DogFrame]
            case .backingUp: DogPose.runs
            case .checking: DogPose.sniffs
            case .needsAttention: DogPose.asks
            }
        let length = loop.map(\.milliseconds).reduce(0, +)
        guard length > 0 else { return [] }
        return Array(repeating: loop, count: max(1, sceneLength / length)).flatMap { $0 }
    }

    private static let sceneLength = 4000
    /// Between two scenes. A dog that never rests would distract from work, and use the battery.
    static let pause = Duration.seconds(60)
}

/// Shows the dog in the menu bar.
@MainActor
final class DogPlayer {
    private let show: (NSImage) -> Void
    private let reducesMotion: () -> Bool
    private var dog: Situation.Dog?
    private var task: Task<Void, Never>?

    init(reducesMotion: @escaping () -> Bool, show: @escaping (NSImage) -> Void) {
        self.reducesMotion = reducesMotion
        self.show = show
    }

    /// Goes over to this state. Does nothing if the dog is in it already.
    func play(_ new: Situation.Dog) {
        guard new != dog else { return }
        let change = dog.map { DogShow.change(from: $0, to: new) } ?? []
        dog = new
        task?.cancel()
        task = Task {
            await play(change + DogShow.scene(for: new))
            guard !Task.isCancelled else { return }
            show(DogShow.still(for: new).image)
            guard !DogShow.scene(for: new).isEmpty else { return }
            while (try? await Task.sleep(for: DogShow.pause)) != nil {
                await play(DogShow.scene(for: new))
                guard !Task.isCancelled else { return }
                show(DogShow.still(for: new).image)
            }
        }
    }

    private func play(_ frames: [DogFrame]) async {
        for frame in frames {
            guard !Task.isCancelled, !reducesMotion() else { return }
            show(frame.pose.image)
            try? await Task.sleep(for: .milliseconds(frame.milliseconds))
        }
    }
}
