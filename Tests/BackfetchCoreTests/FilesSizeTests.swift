import Testing

@testable import BackfetchCore

struct FilesSizeTests {
    private let home = "/Users/example"

    private func leavingOut(_ names: String..., scope: Selection.Scope = .myFiles) throws
        -> Selection
    {
        var selection = Selection(scope: scope)
        for name in names { try selection.leaveOut("\(home)/\(name)", home: home) }
        return selection
    }

    private func measured(_ selection: Selection) -> FilesSize {
        FilesSize(
            selection: selection, bytes: 1000,
            folders: [
                .init(path: "\(home)/Music", bytes: 100), .init(path: "\(home)/Movies", bytes: 600),
            ],
            unmeasured: ["\(home)/Movies/Clips", "\(home)/Movies 2"])
    }

    @Test func theLargestFolderIsTheFirst() {
        #expect(measured(Selection()).folders.map(\.bytes) == [600, 100])
    }

    @Test func aFolderThatWasMeasuredCanBeLeftOutWithoutMeasuringAgain() throws {
        let size = measured(try leavingOut("Downloads"))
        let one = try #require(size.applying(leavingOut("Downloads", "Movies")))
        #expect(one.bytes == 400 && one.folders.map(\.path) == ["\(home)/Music"])
        // What is unknown in it does not matter any more.
        #expect(one.unmeasured == ["\(home)/Movies 2"])
        let both = try #require(size.applying(leavingOut("Music", "Movies", "Downloads")))
        #expect(both.bytes == 300 && both.folders.isEmpty)
        #expect(one.applying(both.selection) == both && size.applying(size.selection) == size)
    }

    /// Too little would look as if it fits.
    @Test func everythingElseHasToBeMeasuredAgain() throws {
        let size = measured(try leavingOut("Downloads"))
        // Backed up again, another choice, only a part of a folder, and one that was not measured.
        for other in [
            try leavingOut("Movies"), Selection(), try leavingOut("Downloads", scope: .everything),
            try leavingOut("Downloads", "Movies/Clips"), try leavingOut("Downloads", "New"),
        ] {
            #expect(size.applying(other) == nil)
        }
    }

    @Test func everyFolderThatIsNotSplitCanBeLeftOut() throws {
        for folder in FilesSize.foldersToSplit(home: home) {
            var selection = Selection()
            // `Library` itself is split.
            if folder == home { continue }
            try selection.leaveOut("\(folder)/a", home: home)
            #expect(selection.leftOut == ["\(folder)/a"])
        }
    }
}
