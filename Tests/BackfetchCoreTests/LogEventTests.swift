import Foundation
import Testing

@testable import BackfetchCore

struct LogEventTests {
    private static let versions = LogEvent.Versions(
        app: "1.2.3", system: .init(majorVersion: 26, minorVersion: 1, patchVersion: 0))
    private static let id = UUID()

    private func line(_ event: LogEvent, _ destination: Destination? = nil) throws -> String {
        let zone = try #require(TimeZone(secondsFromGMT: 3600))
        return event.line(
            at: Date(timeIntervalSince1970: 0), in: zone,
            location: destination.map { LogLocation(id: Self.id, $0) })
    }

    private func words(_ event: LogEvent) throws -> String {
        String(try line(event).dropFirst("1970-01-01 01:00:00+0100  ".count).dropLast())
    }

    @Test func aLineSaysWhenWhereAndWhat() throws {
        #expect(
            try line(.appOpened(Self.versions))
                == "1970-01-01 01:00:00+0100  App opened. Backfetch 1.2.3, macOS 26.1.0.\n")
        let disk = Destination.folder(try .init(volume: UUID(), path: "Private/Backup"))
        #expect(
            try line(.backupStarted(isRequested: true, Self.versions), disk)
                == "1970-01-01 01:00:00+0100  Disk \(Self.id.uuidString.prefix(4)): Backup started, "
                + "asked for by the user. Backfetch 1.2.3, macOS 26.1.0.\n")
    }

    @Test func endsAreToldApart() throws {
        let missed = MissedItem(path: "/a", reason: "b")
        let ends: [(Status.Outcome, String)] = [
            (.complete(vanished: []), "Backup ended: complete."),
            (
                .complete(vanished: ["/a", "/b"]),
                "Backup ended: complete. Deleted or moved meanwhile: 2."
            ),
            (
                .incomplete(missed: [missed]),
                "Backup ended: incomplete. Files or folders missed: 1."
            ),
            (
                .failed(reason: FullDisk.backupDisk.explanation),
                "Backup ended: failed. The backup disk is full."
            ),
            (.stopped, "Backup ended: stopped by the user or a shutdown."),
            (.waitingForDisk, "No backup: the disk is not connected."),
            (.waitingForWiFi, "No backup: this Mac is on a hotspot."),
        ]
        for (outcome, text) in ends {
            #expect(try words(.backupEnded(.init(outcome))) == text)
        }
    }

    @Test func knownReasonsAreRecognised() {
        #expect(LogProblem(reason: FullDisk.mac.explanation, details: nil) == .full(.mac))
        #expect(
            LogProblem(reason: "x", details: "dial tcp: lookup nas.example.com")
                == .known(.noConnection))
        #expect(LogProblem(reason: "x", details: "y") == .unnamed)

        var watch = BackupWatch(now: .zero, isDownloading: true)
        watch.record(
            .progress(
                .init(
                    filesDone: 1, totalFiles: 2, bytesDone: 1, totalBytes: 2,
                    currentFiles: ["/secret"])), now: .zero)
        let still = watch.reasonToStop(now: .seconds(3600), freeSpace: .max)
        #expect(still?.contains("/secret") == true)
        #expect(LogProblem(reason: still ?? "", details: nil) == .stoodStill)
        let full = watch.reasonToStop(now: .zero, freeSpace: 0)
        #expect(LogProblem(reason: full ?? "", details: nil) == .noSpaceForDownloads)
    }

    // MARK: Private details

    private static let secret = "sEcReT"

    private struct Talkative: DetailedError {
        var description = LogEventTests.secret
        var details: String? = LogEventTests.secret
        var path = LogEventTests.secret
    }

    private enum Choice: Error { case path(String) }

    /// Puts something private into every text that an outcome, an error or a location can have.
    @Test func privateDetailsCannotGetIn() throws {
        let secret = Self.secret
        let causes = [
            "\(secret)", "dial tcp: lookup \(secret)", "Permission denied (\(secret))",
            "open /Users/\(secret)/x: no space left on device", "\(secret) is damaged: \(secret)",
        ]
        var problems: [LogProblem] = []
        for cause in causes {
            problems.append(.init(reason: cause, details: nil))
            problems.append(.init(reason: secret, details: cause))
            problems.append(.init(reason: BackupWatch.stoodStill + cause, details: cause))
        }
        let errors: [any Error] = [
            Talkative(), Choice.path(secret),
            NSError(domain: secret, code: 5, userInfo: [NSLocalizedDescriptionKey: secret]),
            CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: secret]),
            InvalidConfiguration(secret),
        ]
        problems += errors.map { .other(.init($0)) }

        let missed = MissedItem(path: secret, reason: secret)
        var events: [LogEvent] = [
            .appOpened(.init(app: secret, system: .init())),
            .backupStarted(isRequested: false, .init(app: "1.2 \(secret)", system: .init())),
            .backupEnded(.init(.complete(vanished: [secret]))),
            .backupEnded(.init(.incomplete(missed: [missed]))),
            .backupEnded(.init(.failed(reason: secret, details: secret))),
        ]
        for problem in problems {
            events += [
                .backupEnded(.failed(problem)), .checkEnded(problem), .cleanUpEnded(problem),
                .jobFailed(problem), .jobNotSetUp(problem),
            ]
        }
        let key = try #require(
            SSHHostKey(
                rawValue:
                    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"
            ))
        let destinations: [Destination] = [
            .folder(try .init(volume: UUID(), path: secret)),
            .sftp(try .init(user: secret, host: secret, port: 22, path: secret, hostKey: key)),
            .s3(
                try .init(
                    endpoint: "https://\(secret).example.com", bucket: secret.lowercased(),
                    prefix: secret, region: secret.lowercased())),
        ]
        for event in events {
            for destination in destinations {
                let line = try line(event, destination)
                #expect(!line.lowercased().contains(secret.lowercased()), "\(line)")
                // One event is one line.
                #expect(line.filter { $0 == "\n" }.count == 1 && line.last == "\n")
            }
        }
    }

    @Test func errorsAreNamedByTheirKind() {
        #expect(LogProblem.ErrorKind(Choice.path("x")) == .init(Choice.path("y")))
        let error = LogEvent.jobFailed(.other(.init(CocoaError(.fileNoSuchFile))))
        #expect(
            error.line(at: .now, in: .current).hasSuffix("gave up. Cocoa error 4.\n"))
    }
}
