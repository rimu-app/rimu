import Foundation
import IOKit.ps

/// Why heavy background work waits.
public enum PowerHold: CaseIterable, Equatable, Sendable {
    /// The Mac runs on its battery.
    case battery
    /// Low Power Mode is on.
    case lowPower
    /// The Mac is hot enough that the system asks apps to do less.
    case heat

    /// The reason as the Activity window shows it.
    public var text: String {
        switch self {
        case .battery:
            return "Paused on battery"
        case .lowPower:
            return "Paused in Low Power Mode"
        case .heat:
            return "Paused while the Mac is hot"
        }
    }
}

/// Tells heavy background work (indexing for search by meaning) whether to wait.
public protocol PowerConditions: Sendable {
    /// Whether heavy background work should wait right now.
    ///
    /// - Returns: The reason to wait, or `nil` to run.
    func hold() -> PowerHold?
}

/// Never asks to wait (tests, and processes that do no heavy work).
public struct NoPowerHold: PowerConditions {
    /// Create it.
    public init() {}

    /// See `PowerConditions.hold()`.
    ///
    /// - Returns: Always `nil`.
    public func hold() -> PowerHold? {
        nil
    }
}

/// The Mac's own conditions: wait on battery, in Low Power Mode, and while
/// the system reports serious or critical heat.
public struct SystemPowerConditions: PowerConditions {
    /// Create it.
    public init() {}

    /// See `PowerConditions.hold()`; reads the power source and the process's power state.
    ///
    /// - Returns: The reason to wait, or `nil` to run.
    public func hold() -> PowerHold? {
        let process: ProcessInfo = .processInfo
        return Self.hold(
            onBattery: Self.isOnBattery(), lowPowerMode: process.isLowPowerModeEnabled, thermalState: process.thermalState)
    }

    /// Decide from the three readings. Heat comes first, then Low Power Mode, then the battery.
    ///
    /// - Parameters:
    ///   - onBattery: Whether the Mac draws from its battery.
    ///   - lowPowerMode: Whether Low Power Mode is on.
    ///   - thermalState: The system's thermal state.
    /// - Returns: The reason to wait, or `nil` to run.
    static func hold(onBattery: Bool, lowPowerMode: Bool, thermalState: ProcessInfo.ThermalState) -> PowerHold? {
        switch thermalState {
        case .serious, .critical:
            return .heat
        case .nominal, .fair:
            break
        @unknown default:
            // A state added by a later macOS: treat it as hot, the careful choice.
            return .heat
        }
        if lowPowerMode {
            return .lowPower
        }
        return onBattery ? .battery : nil
    }

    /// Whether the Mac draws from its battery (false for a desktop Mac and
    /// when the power source cannot be read).
    ///
    /// - Returns: `true` on battery power.
    static func isOnBattery() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue()
        else {
            return false
        }
        return (source as String) == kIOPMBatteryPowerKey
    }
}
