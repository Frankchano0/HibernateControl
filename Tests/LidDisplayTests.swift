import Foundation
import IOKit.pwr_mgt

@main
struct LidDisplayTests {
    enum VerificationError: Error {
        case assertionQueryFailed(IOReturn)
        case assertionsMissing(Int32)
        case displaySleepPrevented(String)
        case userActivityDeclared(String)
    }

    @MainActor
    static func main() throws {
        try verifyCaffeinate(name: "standard", launch: ShellHelper.launchCaffeinate)
        try verifyCaffeinate(name: "light", launch: ShellHelper.launchCaffeinateLight)
        print("PASS: both managed caffeinate modes allow display sleep")
        let controller = LidDisplayController()
        precondition(controller.start() == kIOReturnSuccess, "Cannot register real lid notifications")
        precondition(controller.isRunning)
        precondition(controller.start() == kIOReturnSuccess, "Repeated start must be safe")
        controller.stop()
        precondition(!controller.isRunning)
        precondition(controller.start() == kIOReturnSuccess, "Cannot restart real lid notifications")
        controller.stop()
        precondition(!controller.isRunning)
        print("PASS: real lid monitor starts, stops, and restarts")
    }

    private static func verifyCaffeinate(name: String, launch: () throws -> Process) throws {
        let process = try launch()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let types = try assertionTypes(for: process.processIdentifier)
            if types.contains(kIOPMAssertionTypePreventUserIdleSystemSleep as String) {
                guard !types.contains(kIOPMAssertionTypePreventUserIdleDisplaySleep as String) else {
                    throw VerificationError.displaySleepPrevented(name)
                }
                guard !types.contains("UserIsActive") else {
                    throw VerificationError.userActivityDeclared(name)
                }
                print("PASS: \(name) assertions = \(types.sorted())")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw VerificationError.assertionsMissing(process.processIdentifier)
    }

    private static func assertionTypes(for pid: Int32) throws -> Set<String> {
        var assertions: Unmanaged<CFDictionary>?
        let result = IOPMCopyAssertionsByProcess(&assertions)
        guard result == kIOReturnSuccess, let assertions else {
            throw VerificationError.assertionQueryFailed(result)
        }
        let byProcess = assertions.takeRetainedValue() as NSDictionary
        let entries = byProcess[NSNumber(value: pid)] as? [[String: Any]] ?? []
        return Set(entries.compactMap { $0[kIOPMAssertionTypeKey as String] as? String })
    }
}
