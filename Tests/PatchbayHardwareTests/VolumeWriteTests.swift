import PatchbayCore
@testable import PatchbayHardware
import Testing

@Suite("Volume writes")
struct VolumeWriteTests {
    private let output = Device(id: 3, uid: "monitor", name: "Display")

    @Test func draggingWhileTheMonitorIsBusy() throws {
        var writes = VolumeWrites()
        let runningTask = writes.enqueue(device: output, value: 0.5)
        let running = try #require(runningTask)
        #expect(running.take()?.1 == 0.5)
        var tasks: [VolumeWrites.Write] = []
        var refreshed = output
        for step in 0...1000 {
            refreshed.active.toggle()
            refreshed.available.toggle()
            refreshed.name = "Display \(step)"
            if let task = writes.enqueue(device: refreshed, value: Float(step) / 1000) {
                tasks.append(task)
            }
        }
        try #require(tasks.count == 1)
        let (device, level) = try #require(tasks[0].take())
        #expect(device == refreshed)
        #expect(level == 1)
        #expect(tasks[0].take() == nil)
        let later = writes.enqueue(device: output, value: 0.25)
        #expect(later != nil)
    }

    @Test func differentInputsOrReusedIDsStartNewWrites() throws {
        for different in [Device(id: 3, uid: "monitor", direction: .input),
                          Device(id: 3, uid: "speakers"), Device(id: 8, uid: "monitor")] {
            var writes = VolumeWrites()
            let previousTask = writes.enqueue(device: output, value: 0.5)
            let previous = try #require(previousTask)
            let nextTask = writes.enqueue(device: different, value: 0.75)
            let next = try #require(nextTask)
            #expect(previous.take()?.1 == 0.5)
            #expect(next.take()?.1 == 0.75)
        }
    }

    @Test func muteAndRouteChangesSeparatePendingWrites() throws {
        var writes = VolumeWrites()
        let beforeTask = writes.enqueue(device: output, value: 0.8)
        let before = try #require(beforeTask)
        writes.endSequence()
        let afterTask = writes.enqueue(device: output, value: 0.1)
        let after = try #require(afterTask)
        #expect(before.take()?.1 == 0.8)
        #expect(after.take()?.1 == 0.1)
    }
}
