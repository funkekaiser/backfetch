import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

/// The menu shows the first paragraph of a message. It has to be short.
struct BriefMessageTests {
    @Test func theMenuSaysWhatIsWrongInThreeSentences() {
        let errors: [any DetailedError] =
            [
                RepositoryError.restic(.noRepository, reason: nil),
                RepositoryError.restic(.locked, reason: nil),
                RepositoryError.restic(.wrongPassword, reason: nil),
                RepositoryError.restic(.stopped, reason: nil),
                RepositoryError.restic(.other(1), reason: "x"),
                RepositoryError.noAnswer(reason: nil), RepositoryError.damaged("x"),
                RepositoryError.laterBackup(.now), RepositoryError.noCompleteBackup,
                RepositoryError.tooLittleSpace, RepositoryError.unexpectedOutput("x"),
            ]
            + [
                LaunchProblem.notTurnedOn(5), .notTurnedOff(5), .notStarted(5), .notStopped(5),
                .notSaved("x"), .noApp, .notMoved, .moved,
            ]
            + [.readRecoveryKey, .readLogin, .change].map {
                KeychainFailure(status: -25308, attempt: $0)
            }
        for error in errors {
            #expect(sentences(Explanation(error).brief) <= 3, "\(error)")
        }
        for text in [
            WrongRepository().description, ReadOnlyDestination(isForbidden: true).description,
            ReadOnlyDestination(isForbidden: false).description,
            UnansweredFolder(path: "/a").description,
        ] { #expect(sentences(Explanation(text).brief) <= 3, "\(text)") }
        // With the sentence that keeps people from deleting the wrong thing.
        #expect(sentences(Explanation(RepositoryError.spaceDidNotAppear).brief) == 3)
    }

    private func sentences(_ text: String) -> Int {
        text.matches(of: /[.!?](?=\s|$)/).count
    }
}
