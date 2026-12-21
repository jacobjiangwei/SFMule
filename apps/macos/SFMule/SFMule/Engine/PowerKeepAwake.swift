import Foundation
import IOKit.pwr_mgt

actor PowerKeepAwake {
    private var activeCount = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0

    func acquire(reason: String = "SFMule Agent 正在执行任务") {
        activeCount += 1
        guard activeCount == 1 else { return }
        let cfReason = reason as CFString
        var dispID: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            cfReason,
            &dispID
        ) == kIOReturnSuccess {
            displayAssertionID = dispID
        }
        var sysID: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            cfReason,
            &sysID
        ) == kIOReturnSuccess {
            systemAssertionID = sysID
        }
    }

    func release() {
        guard activeCount > 0 else { return }
        activeCount -= 1
        guard activeCount == 0 else { return }
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
        if systemAssertionID != 0 {
            IOPMAssertionRelease(systemAssertionID)
            systemAssertionID = 0
        }
    }

    var isHoldingAssertion: Bool { activeCount > 0 && (displayAssertionID != 0 || systemAssertionID != 0) }
}
