import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Holds IOKit power assertions so the Mac can keep serving media when idle
/// or when the lid is closed. Closed-lid wake requires AC power; macOS will
/// still sleep on battery when the lid shuts.
final class SleepPrevention {
    private var idleAssertion: IOPMAssertionID = 0
    private var systemAssertion: IOPMAssertionID = 0
    private var activity: NSObjectProtocol?
    private(set) var isHeld = false

    deinit {
        release()
    }

    var isOnACPower: Bool {
        Self.onACPower()
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            acquire()
        } else {
            release()
        }
    }

    private func acquire() {
        if isHeld { return }
        let reason = "Mac DLNA Server is sharing media" as CFString

        var idle: IOPMAssertionID = 0
        let idleStatus = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &idle
        )
        if idleStatus == kIOReturnSuccess {
            idleAssertion = idle
        }

        // This is the assertion that can keep a portable running with the lid
        // closed. Apple only honors it on AC power.
        var system: IOPMAssertionID = 0
        let systemStatus = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &system
        )
        if systemStatus == kIOReturnSuccess {
            systemAssertion = system
        }

        activity = ProcessInfo.processInfo.beginActivity(
            options: [
                .idleSystemSleepDisabled,
                .suddenTerminationDisabled,
                .automaticTerminationDisabled
            ],
            reason: "Mac DLNA Server is sharing media"
        )

        isHeld = idleAssertion != 0 || systemAssertion != 0 || activity != nil
    }

    private func release() {
        if idleAssertion != 0 {
            IOPMAssertionRelease(idleAssertion)
            idleAssertion = 0
        }
        if systemAssertion != 0 {
            IOPMAssertionRelease(systemAssertion)
            systemAssertion = 0
        }
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        isHeld = false
    }

    static func onACPower() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let state = desc[kIOPSPowerSourceStateKey] as? String
            else { continue }
            if state == kIOPSACPowerValue {
                return true
            }
        }
        return false
    }
}
