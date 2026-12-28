import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// The power supply of this Mac.
public enum Power {
    /// Whether it runs on battery right now. False if that cannot be found out.
    public static var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return false }
        return source as String == kIOPMBatteryPowerKey
    }

    /// Keeps the Mac awake meanwhile, but only on mains power: macOS ignores this wish on battery, also if the
    /// Mac is unplugged later.
    public static func keepingAwake<Result>(_ body: () throws -> Result) rethrows -> Result {
        var id = IOPMAssertionID()
        // If macOS refuses, the backup may be interrupted by sleep and goes on afterwards.
        let answer = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), "Backfetch is backing up" as CFString, &id)
        defer { if answer == kIOReturnSuccess { IOPMAssertionRelease(id) } }
        return try body()
    }
}
