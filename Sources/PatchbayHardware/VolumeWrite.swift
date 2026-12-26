import PatchbayCore
import Synchronization

package struct VolumeWrites {
    private var queued: Write?

    package init() {}

    package mutating func enqueue(device: Device, value: Float) -> Write? {
        if queued?.replace(for: device, value: value) == true { return nil }
        let write = Write(device: device, value: value)
        queued = write
        return write
    }

    package mutating func endSequence() {
        queued = nil
    }

    package final class Write: Sendable {
        private let pending: Mutex<(Device, Float)?>

        fileprivate init(device: Device, value: Float) {
            pending = Mutex((device, value))
        }

        fileprivate func replace(for device: Device, value: Float) -> Bool {
            pending.withLock { current in
                guard let (target, _) = current, target.sameEndpoint(as: device) else { return false }
                current = (device, value)
                return true
            }
        }

        package func take() -> (Device, Float)? {
            pending.withLock { current in
                defer { current = nil }
                return current
            }
        }
    }
}
