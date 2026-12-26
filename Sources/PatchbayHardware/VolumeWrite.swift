import PatchbayCore
import Synchronization

package struct VolumeWrites {
    private var batch = Batch()

    package init() {}

    package func enqueue(device: Device, value: Float) -> Write? {
        let key = device.endpoint
        return batch.pending.withLock { pending in
            if let entry = pending[key] {
                pending[key] = (entry.id, device, value)
                return nil
            }
            let write = Write(batch: batch, key: key)
            pending[key] = (ObjectIdentifier(write), device, value)
            return write
        }
    }

    package mutating func endSequence() {
        batch = Batch()
    }

    fileprivate final class Batch: Sendable {
        let pending = Mutex<[Device.Endpoint: (id: ObjectIdentifier, device: Device, value: Float)]>([:])
    }

    package final class Write: Sendable {
        private let batch: Batch
        private let key: Device.Endpoint

        fileprivate init(batch: Batch, key: Device.Endpoint) {
            self.batch = batch
            self.key = key
        }

        deinit { _ = take() }

        package func take() -> (Device, Float)? {
            batch.pending.withLock { pending in
                guard let entry = pending[key], entry.id == ObjectIdentifier(self) else { return nil }
                pending[key] = nil
                return (entry.device, entry.value)
            }
        }
    }
}
