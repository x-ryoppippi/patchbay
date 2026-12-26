import CoreAudio
import PatchbayCore
import Testing
@testable import PatchbayHardware

@Suite("AirPods hardware decisions")
struct AirPodsStereoHFPTests {
    @Test func checksEveryLevelBeforeSilencingAndReportsPartialWrites() {
        let channels = [UInt32(1), 2].map {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: $0)
        }
        for invalid: Float? in [nil, .nan, -0.5, 1.5] {
            let result = AirPodsStereoHFP.silence(channels, read: { $0.mElement == 1 ? 0.5 : invalid }, write: { _ in
                Issue.record("An unreadable channel must prevent writes")
                return true
            })
            #expect(result == .failure)
        }
        #expect(AirPodsStereoHFP.silence([], read: { _ in nil }, write: { _ in true }) == .failure)
        for failed: UInt32 in [0, 1, 2] {
            var written: [UInt32] = []
            let result = AirPodsStereoHFP.silence(channels, read: { _ in 0.8 }, write: { address in
                written.append(address.mElement)
                return address.mElement != failed
            })
            #expect(written == [1, 2])
            #expect(result == (failed == 0 ? .success : .failure))
        }
    }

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
