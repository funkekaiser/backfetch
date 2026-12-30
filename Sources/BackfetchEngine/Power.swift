import Foundation
import IOKit.pwr_mgt

/// The power supply of this Mac.
public enum Power {
    /// Keeps the Mac awake meanwhile, but only on mains power: macOS ignores this wish on battery, also if the
    /// Mac is unplugged later.
    ///
    /// - Parameter reason: what is going on, for the lists of macOS.
    public static func keepingAwake<Result>(
        _ reason: String, _ body: () throws -> Result
    ) rethrows -> Result {
        var id = IOPMAssertionID()
        // If macOS refuses, the work may be interrupted by sleep and goes on afterwards.
        let answer = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        defer { if answer == kIOReturnSuccess { IOPMAssertionRelease(id) } }
        return try body()
    }
}
