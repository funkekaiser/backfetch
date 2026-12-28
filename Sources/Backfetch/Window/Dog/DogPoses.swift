import CoreGraphics

/// All pictures of the dog.
extension DogPose {
    // MARK: Lying

    static let asleep = lying(eye: .closed)
    private static let asleepTailUp = lying(eye: .closed, tail: "M5 16C2.5 16 1.8 14.5 2.2 12.4")
    private static let breathingIn = lying(
        eye: .closed, back: "M3.4 17C2.4 11.7 5.5 9.1 10 9.1C14.5 9.1 18 10.75 18.5 17Z")
    private static let breathedIn = lying(
        eye: .closed, back: "M3.4 17C2.4 11.3 5.5 8.7 10 8.7C14.5 8.7 18 10.55 18.5 17Z")
    private static let awake = lying(eye: .open)
    private static let headUp = DogPose(
        body: awake.body + [.line(5, "M14 13.5L15.8 11.5")], head: CGPoint(x: 15.7, y: 11.7), ear: 4
    )

    private static func lying(
        eye: Eye, back: String = "M3.4 17C2.4 12.2 5.5 9.6 10 9.6C14.5 9.6 18 11 18.5 17Z",
        tail: String = "M5 16L2.6 16C1.4 16 1 15.2 1.3 14.2"
    ) -> DogPose {
        DogPose(
            body: [.area(back), .line(1.8, tail), .line(2, "M16 16L20.5 16")],
            head: CGPoint(x: 15.7, y: 15.7), ear: 22, eye: eye)
    }

    // MARK: Getting up and lying down

    private static let stretching = DogPose(
        body: legs("M5 12L5 16", "M8 12L8 16", "M13.5 16L20.5 16") + [
            .line(1.8, "M4.2 8.6Q2.41 7.4 2.45 4.14"), .line(5.8, "M6.2 9.8L13.8 13.2"),
            .line(5, "M13.8 13L15.6 12.6"),
        ],
        head: CGPoint(x: 16.33, y: 12.48), turn: -10, ear: 8)
    private static let stretched = DogPose(
        body: legs("M5 11L5 16", "M8 11L8 16", "M13.5 16L22 16") + [
            .line(1.8, "M4.2 7.6Q2.61 6.4 2.88 3.25"), .line(5.6, "M6.2 9L13.4 13.7"),
            .line(4.6, "M13.6 13.4L15.8 13.2"),
        ],
        head: CGPoint(x: 16.47, y: 13.63), turn: -12, ear: 10, eye: .closed)
    private static let crouching = DogPose(
        body: legs("M5 13.5L5 16", "M8 13.5L8 16", "M12 13.5L12 16", "M15 13.5L15 16") + [
            .line(1.8, "M4.2 11.7Q1.84 10.5 1.23 7.32"), .line(6, "M6.2 12L14.2 12"),
            .line(5, "M14 11L15.6 9.6"),
        ],
        head: CGPoint(x: 15.49, y: 9.36), turn: 4, ear: 0)

    // MARK: Standing

    private static let trunk = Part.area(
        "M3 10C3 8 4.3 7 6 7C9.5 7 12 7.3 14 5.5L18 7.5C18.2 11 17 13 14.5 13L6 13C4.2 13 3 12 3 10Z"
    )
    private static let trunkHeadDown = Part.area(
        "M3 10C3 8 4.3 7 6 7L15 7C16.8 7 17.8 8.5 17.8 10C17.3 11.9 16 12.6 14.2 13L6 13"
            + "C4.2 13 3 12 3 10Z")
    private static let straightLegs = legs(
        "M5 11.5L5 16", "M8 11.5L8 16", "M12 11.5L12 16", "M15 11.5L15 16")
    private static let tail = Part.line(1.8, "M4.2 9.2Q2.04 8 1.67 4.72")
    private static let tailHigher = Part.line(1.8, "M4.2 9.2Q2.36 8 2.33 4.72")

    static let standing = DogPose(
        body: straightLegs + [tail, trunk], head: CGPoint(x: 15.7, y: 7.7), ear: 4)
    private static let standingNoseUp = DogPose(
        body: standing.body, head: CGPoint(x: 15.13, y: 7.26), turn: -7, ear: 4)
    private static let reachingDown = DogPose(
        body: straightLegs + [tailHigher, trunkHeadDown], head: CGPoint(x: 15.73, y: 9.67),
        turn: 32, ear: -8)
    private static let liftingFile = DogPose(
        body: reachingDown.body, head: CGPoint(x: 15.3, y: 8), turn: 8, ear: 4, hasFile: true)
    private static let holdingFile = DogPose(
        body: standing.body, head: standing.head, ear: 4, hasFile: true)

    private static func legs(_ paths: String...) -> [Part] { paths.map { .line(2, $0) } }

    // MARK: Running

    static let running = [
        run(
            .low, ear: 4.22,
            [.area("M5 11.5L5.44 14.9L8 11.5Z", line: 2)]
                + legs("M12 11.5L12 16", "M15 11.5L17.11 16")),
        run(
            .high, ear: 16.66,
            [.area("M5 11.5L7.26 15.45L8 11.5Z", line: 2)]
                + legs("M12 11.5L10.26 16", "M15 11.5L15.21 16")),
        run(
            .high, ear: 28.44,
            legs(
                "M5 11.5L5.41 16", "M8 11.5L8.59 16", "M12 11.5L11.59 15.45", "M15 11.5L14.41 15.45"
            )),
        run(
            .low, ear: 27.78,
            [.area("M12 11.5L12.78 14.9L15 11.5Z", line: 2)]
                + legs("M5 11.5L4.66 16", "M8 11.5L9.78 16")),
        run(
            .stretched, ear: 15.34,
            [.area("M12 11.5L14.87 15.45L15 11.5Z", line: 2)]
                + legs("M5 11.5L2.66 16", "M8 11.5L7.6 16")),
        run(
            .stretched, ear: 3.56,
            legs(
                "M5 11.5L2.66 15.45", "M8 11.5L5.49 15.45", "M12 11.5L14.34 16", "M15 11.5L17.51 16"
            )),
    ]

    private enum Stride { case low, high, stretched }

    private static func run(_ stride: Stride, ear: Double, _ legs: [Part]) -> DogPose {
        let (body, head, turn) =
            switch stride {
            case .low: ([tail, trunk], CGPoint(x: 14.81, y: 6.87), -2.0)
            case .high:
                (
                    [
                        .line(1.8, "M4.2 8.7Q2.38 7.5 2.39 4.23"),
                        .area(
                            "M3 9.5C3 7.5 4.3 6.5 6 6.5C9.5 6.5 12 6.8 14 5L18 7C18.2 10.5 17 12.5 14.5 12.5"
                                + "L6 12.5C4.2 12.5 3 11.5 3 9.5Z"),
                    ], CGPoint(x: 15.67, y: 6.65), 0.6
                )
            case .stretched:
                (
                    [.line(1.8, "M4.2 9.2Q1.71 8 .96 4.91"), trunk], CGPoint(x: 14.97, y: 7.07),
                    -4.6
                )
            }
        return DogPose(body: legs + body, head: head, turn: turn, ear: ear, hasFile: true)
    }

    // MARK: Sniffing along the ground

    static let sniffing = [
        sniff(CGPoint(x: 16.84, y: 10.37), turn: 45, ear: -8, straightLegs, tail: sniffingTail),
        sniff(
            CGPoint(x: 16.76, y: 10.97), turn: 39, ear: 14,
            [.area("M5 11.5L6.5 16L8 11.5Z", line: 2)]
                + legs("M12 11.5L10.9 16", "M15 11.5L16.1 16"),
            tail: sniffingTailUp),
        sniff(CGPoint(x: 17.84, y: 10.37), turn: 45, ear: -6, straightLegs, tail: sniffingTail),
        sniff(
            CGPoint(x: 16.76, y: 10.97), turn: 39, ear: -18,
            [.area("M12 11.5L13.5 16L13.2 11.5Z", line: 2)]
                + legs("M5 11.5L3.9 16", "M8 11.5L9.1 16"),
            tail: sniffingTailUp),
    ]
    private static let sniffingTail = "M4.2 9.2Q1.84 8 1.23 4.82"
    private static let sniffingTailUp = "M4.2 9.2Q2.51 8 2.67 4.79"

    private static func sniff(
        _ head: CGPoint, turn: Double, ear: Double, _ legs: [Part], tail: String
    ) -> DogPose {
        DogPose(
            body: legs + [.line(1.8, tail), trunkHeadDown], head: head, turn: turn, ear: ear,
            isSniffing: true)
    }

    // MARK: Sitting

    private static let sittingBody: [Part] = [
        .area(
            "M6.6 17C5.2 12.7 8 10.3 10.8 9.1C13.3 8 14 6.5 14.6 4.8L19.4 6.5C20 10 19.2 13 18 14.2"
                + "L14 17Z"),
        .line(2, "M17 11L17 16"),
    ]
    private static let sittingTail = Part.line(2, "M7.5 16L4.6 16")
    private static let wag = [
        Part.line(2, "M7.5 16Q5 16 3.6 14.9"), .line(2, "M7.5 16Q4.8 15.8 3.8 13.7"),
    ]
    private static let mark: [Part] = [.line(3, "M3.5 2.5L3.5 5.5"), .line(3, "M3.5 9.5L3.5 9.5")]
    private static let markHigher: [Part] = [
        .line(3, "M3.5 1.5L3.5 4.5"), .line(3, "M3.5 8.5L3.5 8.5"),
    ]
    private static let straight = CGPoint(x: 16.7, y: 6.7)
    private static let raised = CGPoint(x: 16.06, y: 7.18)

    /// Sits, with an empty mouth and an exclamation mark.
    static let asking = sitting([sittingTail] + mark)
    private static let sittingQuietly = sitting([sittingTail])
    private static let sittingUp = DogPose(
        body: legs("M6.5 13L8.5 16L5 16", "M12 11L12 16", "M15 11L15 16") + [
            .line(1.8, "M4.2 12.4Q2.3 11.2 2.22 7.91"), .line(6, "M6.8 12.4L14 9.8"),
            .line(5.6, "M14.2 9.6L15.4 7"),
        ],
        head: CGPoint(x: 14.87, y: 6.95), turn: -3, ear: 0)
    private static let askingTailUp = wag.map { sitting([$0] + mark) }
    private static let headRaised = sitting([sittingTail] + mark, head: raised, turn: -6)
    private static let pawOut = sitting(
        [.line(2.3, "M16.5 11Q19 14.5 21 13.8"), sittingTail] + mark, head: raised, turn: -6)
    private static let pawHigh = sitting(
        [.line(2.3, "M16.5 11Q19.5 14 22.3 11.8"), sittingTail] + markHigher,
        head: CGPoint(x: 16.19, y: 7.34), turn: -8)
    private static let pawLow = sitting(
        [.line(2.3, "M16.5 11Q19.5 14 22.6 13"), sittingTail] + mark, head: raised, turn: -6)
    private static let pawDown = sitting(
        [.line(2.3, "M16.5 11Q19 14.5 21 13.8"), sittingTail] + mark,
        head: CGPoint(x: 16.87, y: 6.95), turn: -3)

    private static func sitting(
        _ parts: [Part], head: CGPoint = straight, turn: Double = 0
    ) -> DogPose {
        DogPose(body: sittingBody + parts, head: head, turn: turn, ear: 0)
    }
}

/// A picture of the dog and how long it is shown.
struct DogFrame: Equatable {
    var pose: DogPose
    var milliseconds: Int

    init(_ pose: DogPose, _ milliseconds: Int) {
        self.pose = pose
        self.milliseconds = milliseconds
    }
}

/// The moves of the dog.
extension DogPose {
    static let wakesUp: [DogFrame] = [
        .init(asleep, 60), .init(awake, 150), .init(headUp, 130), .init(stretching, 140),
        .init(stretched, 1000), .init(stretching, 100), .init(standingNoseUp, 110),
        .init(standing, 90),
    ]
    static let picksUpFile: [DogFrame] = [
        .init(standing, 60), .init(reachingDown, 130), .init(liftingFile, 90),
        .init(holdingFile, 80),
    ]
    static let putsDownFile: [DogFrame] = [
        .init(holdingFile, 60), .init(liftingFile, 100), .init(reachingDown, 120),
        .init(standing, 70),
    ]
    static let standsUp: [DogFrame] = [
        .init(sittingQuietly, 80), .init(sittingUp, 120), .init(standing, 90),
    ]
    static let liesDown: [DogFrame] = [
        .init(standing, 80), .init(crouching, 120), .init(headUp, 150), .init(awake, 170),
        .init(asleepTailUp, 130), .init(asleep, 250), .init(breathingIn, 200),
        .init(breathedIn, 700),
        .init(breathingIn, 200), .init(asleep, 120),
    ]
    static let sitsDown: [DogFrame] = [
        .init(standing, 80), .init(sittingUp, 130), .init(askingWithoutMark, 90),
        .init(markAppears, 90), .init(asking, 120),
    ]
    private static let askingWithoutMark = sitting([wag[0]])
    private static let markAppears = sitting([sittingTail] + markHigher)

    static let runs = running.map { DogFrame($0, 90) }
    static let sniffs = sniffing.map { DogFrame($0, 190) }
    /// Wags its tail, then holds up a paw.
    static let asks: [DogFrame] = {
        let up = askingTailUp
        var frames = [DogFrame(asking, 700)]
        for _ in 0..<3 {
            frames += [.init(up[0], 90), .init(up[1], 110), .init(up[0], 90), .init(asking, 110)]
        }
        return frames + [
            .init(headRaised, 260), .init(pawOut, 100), .init(pawHigh, 170), .init(pawLow, 140),
            .init(pawHigh, 170), .init(pawLow, 140), .init(pawHigh, 420), .init(pawDown, 110),
            .init(asking, 1500),
        ]
    }()
}
