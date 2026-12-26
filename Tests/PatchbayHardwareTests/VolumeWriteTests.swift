import PatchbayCore
@testable import PatchbayHardware
import Testing

@Suite("Volume writes")
struct VolumeWriteTests {
    @Test func draggingWhileTheMonitorIsBusy() {
        let device = Device(id: 3, uid: "monitor")
        let queued = VolumeWrite(device: device, value: 0.5)
        for step in 0...1000 {
            #expect(queued.replace(for: device, value: Float(step) / 1000))
        }
        #expect(queued.take() == 1)
        #expect(!queued.replace(for: device, value: 0.25))
        #expect(queued.take() == nil)
    }

    @Test func differentInputsOrReusedIDsStartNewWrites() {
        let output = Device(id: 3, uid: "monitor")
        let queued = VolumeWrite(device: output, value: 0.5)
        #expect(!queued.replace(for: Device(id: 3, uid: "monitor", direction: .input), value: 0))
        #expect(!queued.replace(for: Device(id: 3, uid: "speakers"), value: 0))
        #expect(!queued.replace(for: Device(id: 8, uid: "monitor"), value: 0))
        #expect(queued.take() == 0.5)
    }
}
