import Foundation
import IOKit
import IOKit.pwr_mgt
import Darwin
import OSLog

/// 合盖不睡眠期间监听真实盖子状态，并独立关闭显示器。
@MainActor
final class LidDisplayController {
    // IOPM.h 的 kIOPMMessageClamshellStateChange 宏无法由 Swift 直接导入。
    private static let clamshellStateMessage: UInt32 = 0xe0034100
    private var rootDomain: io_service_t = 0
    private var notification: io_object_t = 0
    private var notificationPort: IONotificationPortRef?
    private var previousClosed: Bool?
    private var wakeAssertion = IOPMAssertionID(kIOPMNullAssertionID)
    private let logger = Logger(subsystem: "com.frankyz.hibernatecontrol", category: "LidDisplay")

    var isRunning: Bool { notificationPort != nil }

    /// 注册后立即读取状态，覆盖启动时已经合盖的情况。
    func start() -> IOReturn {
        guard !isRunning else { return kIOReturnSuccess }
        rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != 0 else { return kIOReturnNotFound }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            stop()
            return kIOReturnNoMemory
        }
        notificationPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let result = IOServiceAddInterestNotification(
            port, rootDomain, kIOGeneralInterest,
            { context, _, messageType, _ in
                guard let context else { return }
                MainActor.assumeIsolated {
                    guard messageType == LidDisplayController.clamshellStateMessage else { return }
                    let controller = Unmanaged<LidDisplayController>.fromOpaque(context).takeUnretainedValue()
                    let status = controller.updateDisplay()
                    if status != kIOReturnSuccess {
                        // 一次性动作失败只记录日志，不拆除结构性监控。
                        controller.logger.error("Lid display action failed: \(status)")
                    }
                }
            },
            Unmanaged.passUnretained(self).toOpaque(), &notification
        )
        guard result == kIOReturnSuccess else {
            stop()
            return result
        }
        let status = updateDisplay()
        if status != kIOReturnSuccess {
            logger.error("Initial lid display action failed: \(status)")
        }
        logger.notice("Lid display monitoring started")
        return kIOReturnSuccess
    }

    func stop() {
        if notification != 0 { IOObjectRelease(notification) }
        notification = 0
        if let notificationPort { IONotificationPortDestroy(notificationPort) }
        notificationPort = nil
        if rootDomain != 0 { IOObjectRelease(rootDomain) }
        rootDomain = 0
        previousClosed = nil
    }

    private func updateDisplay() -> IOReturn {
        guard rootDomain != 0 else { return kIOReturnNotOpen }
        guard let value = IORegistryEntryCreateCFProperty(
            rootDomain, kAppleClamshellStateKey as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue(), CFGetTypeID(value) == CFBooleanGetTypeID() else {
            // 无盖设备不发布该属性；读取落空不算失败，监控保持注册等待后续事件。
            return kIOReturnSuccess
        }
        let closed = CFBooleanGetValue((value as! CFBoolean))
        guard previousClosed != closed else { return kIOReturnSuccess }
        let wasClosed = previousClosed
        previousClosed = closed
        logger.notice("Lid closed: \(closed, privacy: .public)")
        if closed {
            return turnOffDisplays()
        }
        guard wasClosed == true else { return kIOReturnSuccess }
        // 开盖后恢复显示；此声明由系统按显示器空闲设置自动超时。
        if wakeAssertion != IOPMAssertionID(kIOPMNullAssertionID) {
            IOPMAssertionRelease(wakeAssertion)
        }
        return IOPMAssertionDeclareUserActivity(
            "HibernateControl lid opened" as CFString, kIOPMUserActiveLocal, &wakeAssertion
        )
    }

    /// 直接运行系统 pmset，不经 shell，也不需要管理员权限。
    private func turnOffDisplays() -> IOReturn {
        var child: pid_t = 0
        var arguments = [strdup("/usr/bin/pmset"), strdup("displaysleepnow"), nil]
        defer { arguments.forEach { free($0) } }
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        let result = posix_spawn(&child, "/usr/bin/pmset", nil, nil, &arguments, &environment)
        guard result == 0 else { return kIOReturnError }
        var status: Int32 = 0
        guard waitpid(child, &status, 0) == child, status == 0 else { return kIOReturnError }
        return kIOReturnSuccess
    }
}
