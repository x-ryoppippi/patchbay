import PatchbayCore
import Synchronization

package final class VolumeWrite: Sendable {
    private let device: Device
    private let pending: Mutex<Float?>

    package init(device: Device, value: Float) {
        self.device = device
        pending = Mutex(value)
    }

    package func replace(for device: Device, value: Float) -> Bool {
        guard self.device == device else { return false }
        return pending.withLock { level in
            guard level != nil else { return false }
            level = value
            return true
        }
    }

    package func take() -> Float? {
        pending.withLock { level in
            defer { level = nil }
            return level
        }
    }
}
