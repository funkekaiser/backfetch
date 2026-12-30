import Testing

@testable import BackfetchCore

struct ResticFailureTests {
    @Test func readsExitCodes() {
        #expect(ResticFailure(exitCode: 0) == nil)
        #expect(ResticFailure(exitCode: 10) == .noRepository)
        #expect(ResticFailure(exitCode: 11) == .locked)
        #expect(ResticFailure(exitCode: 12) == .wrongPassword)
        #expect(ResticFailure(exitCode: 130) == .stopped)
        #expect(ResticFailure(exitCode: 1) == .other(1))
        #expect(ResticFailure(exitCode: 137) == .other(137))
    }

    private let interrupted =
        #"{"message_type":"exit_error","code":130,"message":"Fatal: context canceled\ns3:x"}"#

    @Test func theOutputOfSSHSaysMoreThanTheFinalError() {
        let lines = [
            "subprocess ssh: ** WARNING: connection is not using a post-quantum key exchange",
            "subprocess ssh: user@example.org: Permission denied (publickey).",
            "subprocess ssh: Warning: Permanently added 'example.org' to the list of known hosts.",
            """
            {"message_type":"exit_error","code":1,"message":"Fatal: unable to open repository at \
            sftp:x: unable to start the sftp session, error: unexpected EOF"}
            """,
        ]
        #expect(
            ResticFailure.reason(in: lines) == "user@example.org: Permission denied (publickey).")
    }

    /// Many servers greet everyone, so output of `ssh` alone does not mean that it failed.
    @Test func aGreetingFromTheServerDoesNotHideTheFinalError() {
        let greeting = "subprocess ssh: Authorized users only"
        let full =
            #"{"message_type":"exit_error","code":1,"message":"Fatal: unable to save snapshot: no space"}"#
        #expect(
            ResticFailure.reason(in: [greeting, full]) == "unable to save snapshot: no space")
        let closed = "subprocess ssh: Connection to example.org closed by remote host."
        let broken =
            #"{"message_type":"exit_error","code":1,"message":"Fatal: ssh command exited: exit status 255"}"#
        #expect(
            ResticFailure.reason(in: [greeting, closed, broken])
                == "Connection to example.org closed by remote host.\nssh command exited: exit status 255"
        )
        let killed =
            #"{"message_type":"exit_error","code":1,"message":"Fatal: unable to save snapshot: ssh command exited: signal: killed"}"#
        #expect(
            ResticFailure.reason(in: [greeting, killed])
                == "Authorized users only\nunable to save snapshot: ssh command exited: signal: killed"
        )
    }

    /// Without a connection, restic always ends with the same words. They only count if ssh does not say more.
    @Test func sshKnowsBestWhyThereIsNoConnection() {
        let final =
            #"{"message_type":"exit_error","code":1,"message":"Fatal: unable to open repository at sftp:x: unable to start the sftp session, error: unexpected EOF"}"#
        let refused = "me@example.org: Permission denied (publickey)."
        #expect(ResticFailure.reason(in: ["subprocess ssh: " + refused, final]) == refused)
        let closed = ResticFailure.reason(
            in: ["subprocess ssh: Connection closed by 127.0.0.1 port 22", final])
        #expect(closed?.hasPrefix("Connection closed by 127.0.0.1 port 22\n") == true)
        #expect(closed.flatMap { KnownCause(in: $0) } == .noSession)
    }

    /// Whichever of the two names a cause that we know is enough, and what restic says comes first.
    @Test(arguments: [
        "ssh command exited: write /tmp/x: no space left on device",
        "unable to open repository at sftp:x: write /tmp/x: no space left on device",
    ])
    func aKnownCauseInTheFinalErrorComesFirst(final: String) {
        for output in ["Authorized users only", "Host key verification failed."] {
            #expect(
                ResticFailure.reason(in: ["subprocess ssh: " + output, "Fatal: " + final]) == final)
        }
    }

    @Test func afterATimeoutTheLastAttemptSaysWhy() {
        let lines = [
            "Stat(<config/>) returned error, retrying after 1.0014s: first: problem",
            "Stat(<config/>) returned error, retrying after 1.4809s: dial tcp: no such host",
            "\rsignal interrupt received, cleaning up ", interrupted,
        ]
        #expect(ResticFailure.reason(in: lines) == "dial tcp: no such host")
    }

    /// Real output of `restic prune`, which knows no JSON.
    @Test func progressDoesNotHideAPlainError() {
        let lines = [
            "loading indexes...", "Fatal: packs from index missing in repo", "",
            "[0:00] 75.00%  3 / 4 packs processed",
        ]
        #expect(ResticFailure.reason(in: lines) == "packs from index missing in repo")
    }

    /// Lines without JSON and without "Fatal:" explain a failure only if nothing better does.
    @Test func plainLinesAreTheLastResort() {
        let plain = "unable to create lock in backend: permission denied"
        #expect(ResticFailure.reason(in: ["  first", plain, " "]) == plain)
        #expect(ResticFailure.reason(in: ["Fatal: no: disk", plain]) == "no: disk")
        #expect(ResticFailure.reason(in: [plain, interrupted]) == plain)
        #expect(ResticFailure.reason(in: ["\rsignal interrupt received, cleaning up "]) == nil)
    }

    @Test func otherwiseItIsTheFirstLineOfTheFinalError() {
        let final =
            #"{"message_type":"exit_error","code":1,"message":"Fatal: Fatal: no: disk\nmore"}"#
        #expect(ResticFailure.reason(in: ["noise", final]) == "no: disk")
        #expect(ResticFailure.reason(in: ["plain text", ""]) == "plain text")
        #expect(ResticFailure.reason(in: [interrupted]) == nil)
    }
}
