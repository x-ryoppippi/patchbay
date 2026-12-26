import PatchbayCore
import Synchronization

package struct VolumeWrites {
    private var queued: [Device.Endpoint: Write] = [:]

    package init() {}

    package mutating func enqueue(device: Device, value: Float) -> Write? {
        if queued[device.endpoint]?.replace(for: device, value: value) == true { return nil }
        let write = Write(device: device, value: value)
        queued[device.endpoint] = write
        return write
    }

    package mutating func endSequence() {
        queued.removeAll(keepingCapacity: true)
    }

    package final class Write: Sendable {
        private let pending: Mutex<(Device, Float)?>

        fileprivate init(device: Device, value: Float) {
            pending = Mutex((device, value))
        }

        fileprivate func replace(for device: Device, value: Float) -> Bool {
            pending.withLock { current in
                guard current != nil else { return false }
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
