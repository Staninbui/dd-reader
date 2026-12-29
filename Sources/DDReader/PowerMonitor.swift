import Foundation
import IOKit.ps

/// Tells whether the Mac is currently running on battery or Low Power Mode so background
/// indexing can throttle its batch size and pacing.
protocol PowerStateProviding: Sendable {
    var isThrottled: Bool { get }
}

final class SystemPowerStateProvider: PowerStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var observer: NSObjectProtocol?
    private var runLoopSource: CFRunLoopSource?
    private let onChange: (@Sendable () -> Void)?

    init(onChange: (@Sendable () -> Void)? = nil) {
        self.onChange = onChange
        observer = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.notifyChanged()
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let provider = Unmanaged<SystemPowerStateProvider>.fromOpaque(context).takeUnretainedValue()
            provider.notifyChanged()
        }, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
        }
    }

    var isThrottled: Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        return Self.isOnBatteryPower()
    }

    private func notifyChanged() {
        let callback = lock.withLock { onChange }
        callback?()
    }

    private static func isOnBatteryPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? else {
            return false
        }
        return type == kIOPSBatteryPowerValue
    }
}
