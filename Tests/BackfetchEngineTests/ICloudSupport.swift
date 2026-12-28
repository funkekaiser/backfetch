import BackfetchCore
import Darwin
import Foundation

@testable import BackfetchEngine

/// Tests cannot create iCloud-only files, so a harmless flag that any user may set stands for it.
let iCloudStandInFlag = UInt32(UF_NODUMP)

extension FileSystem {
    static let standIn = FileSystem(iCloudOnlyFlag: iCloudStandInFlag)
}

extension Scratch {
    /// Creates a file whose name keeps exactly these bytes. Foundation would change umlauts.
    func createICloudOnlyFile(_ path: String) throws {
        var folder = url.path
        for component in path.split(separator: "/").dropLast() {
            folder += "/" + component
            guard mkdir(folder, 0o755) == 0 || errno == EEXIST else { throw POSIXFailure("mkdir") }
        }
        let file = self.path(of: path)
        let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        defer { close(descriptor) }
        guard Darwin.write(descriptor, "content", 7) == 7 else { throw POSIXFailure("write") }
        try setICloudOnly(path, true)
    }

    func setICloudOnly(_ path: String, _ on: Bool) throws {
        guard chflags(self.path(of: path), on ? iCloudStandInFlag : 0) == 0 else {
            throw POSIXFailure("chflags")
        }
    }

    func path(of path: String) -> String { url.path + "/" + path }

    /// Scans this folder, or the given ones in it.
    func scan(
        _ sources: [String]? = nil, exclusions: [Exclusion] = [], change: UnnoticedChange? = nil,
        system: FileSystem = .standIn
    ) throws -> ICloudScan {
        try ICloudScan(
            sources: sources?.map(path(of:)) ?? [url.path], exclusions: exclusions, change: change,
            system: system)
    }
}
