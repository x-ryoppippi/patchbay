import CoreAudio
import Testing
@testable import PatchbayHardware

@Suite("AirPods hardware decisions")
struct AirPodsStereoHFPTests {
    @Test func identifiesBluetoothByTransportOrAddressOnEitherRoute() {
        for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE] {
            #expect(isBluetoothAudioDevice(transport: transport, uid: nil))
        }
        for uid in ["08-00-27-10-20-30:output", "aa:bb:cc:dd:ee:ff:Input"] {
            #expect(isBluetoothAudioDevice(transport: kAudioDeviceTransportTypeUnknown, uid: uid))
            #expect(isBluetoothAudioDevice(transport: nil, uid: uid))
        }
        #expect(!isBluetoothAudioDevice(transport: kAudioDeviceTransportTypeBuiltIn, uid: "BuiltInSpeakerDevice"))
        #expect(!isBluetoothAudioDevice(transport: nil, uid: nil))
    }
}
