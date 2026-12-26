import Testing
@testable import PatchbayCore

@Suite("Hardware refreshes")
struct RefreshTests {
    @Test func changesDuringReads() {
        for sequence in 0..<256 {
            var gate = RefreshGate()
            let initial = gate.begin()
            #expect(initial)
            for bit in 0..<8 {
                let started = gate.begin(periodic: sequence & (1 << bit) == 0)
                #expect(!started)
            }
            #expect(gate.finish() == (sequence != 0))
            let next = gate.begin(periodic: true)
            #expect(next)
            #expect(gate.finish() == false)
        }
    }

    @Test func staleReadsAfterUserInput() {
        var gate = RefreshGate()
        gate.invalidate()
        #expect(gate.begin() == true)
        #expect(gate.finish() == false)
        #expect(gate.begin() == true)
        gate.invalidate()
        #expect(gate.begin(periodic: true) == false)
        #expect(gate.finish() == true)
        #expect(gate.begin() == true)
        #expect(gate.finish() == false)
    }

    @Test func controlsAndLidUpdateWithoutDeviceChanges() {
        var model = PickerModel()
        let controls = Controls(volume: .known(0.5), muted: .known(false))
        func apply(closed: Bool, input: Controls, output: Controls) -> Bool {
            model.applyAudio(fixtureDevices(), paired: [], lidClosed: closed, input: input, output: output)
        }
        #expect(apply(closed: false, input: controls, output: controls))
        #expect(!apply(closed: false, input: controls, output: controls))
        #expect(apply(closed: true, input: controls, output: controls))
        #expect(model.lidClosed)
        #expect(apply(closed: true, input: Controls(), output: controls))
        #expect(model.inputControls == Controls())
        #expect(apply(closed: true, input: Controls(), output: Controls()))
        #expect(model.outputControls == Controls())
    }

    @Test func displayInventory() {
        let inventory = FixtureBackend().displayInventory()
        #expect(inventory.displays.count == 2)
        #expect(inventory.screens.map(\.uuid) == inventory.displays.map(\.uuid))
    }
}
