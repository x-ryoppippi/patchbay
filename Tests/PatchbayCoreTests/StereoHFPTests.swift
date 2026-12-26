import Testing
@testable import PatchbayCore

@Suite("Stereo HFP transitions")
struct StereoHFPTests {
    private let pods = StereoHFP.Headset(output: 20, uid: "pods:output", input: 21)
    private let initial = StereoHFP.Audio(left: 0.65, right: 0.65, mutes: [0: false])!
    private let silent = StereoHFP.Audio(left: 0, right: 0, mutes: [0: false])!
    private let call = StereoHFP.Profile.handsFree(stereo: true)

    private func clamped() -> StereoHFP {
        var state = StereoHFP()
        let armed = state.step(device: pods, wanted: true, profile: .music, audio: initial, playing: false, recording: false, now: 0)
        #expect(armed.1 == .arm)
        let switching = state.step(device: pods, wanted: true, profile: call, audio: initial, playing: true, recording: true, now: 1)
        #expect(switching.1 == .silence)
        return state
    }

    @Test(arguments: [false, true], [false, true])
    func disablingOrSwitchingOutputDuringSilence(playing: Bool, recording: Bool) {
        var state = clamped()
        let result = state.step(device: pods, wanted: false, profile: call, audio: silent, playing: playing, recording: recording, now: 1.1)
        if playing || recording {
            #expect(result.1 == .restore(initial))
            #expect(state.headset == pods)
            let released = state.step(device: pods, wanted: false, profile: call, audio: initial, playing: false, recording: false, now: 2)
            #expect(released.1 == .release(initial))
        } else {
            #expect(result.1 == .release(initial))
        }
        #expect(state.headset == nil)
    }

    @Test func quitAndProfileFallback() {
        var state = clamped()
        let quit = state.step(device: pods, wanted: false, profile: call, audio: silent, playing: true, recording: true, now: 1.1, quitting: true)
        #expect(quit.1 == .release(initial))
        #expect(state.headset == nil)
        state = clamped()
        let changing = state.step(device: pods, wanted: false, profile: .unknown, audio: nil, playing: true, recording: false, now: 1.1, quitting: true)
        #expect(changing.1 == .release(initial))
        #expect(state.headset == nil)
        for profile in [StereoHFP.Profile.music, .unknown, .handsFree(stereo: false), call] {
            state = clamped()
            let result = state.step(device: pods, wanted: true, profile: profile, audio: silent, playing: false, recording: false, now: 2.3)
            #expect(result.1 == .restore(initial))
            let next = state.step(device: pods, wanted: true, profile: profile, audio: initial, playing: false, recording: false, now: 4)
            #expect(next.1 == nil)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func failedReleaseKeepsItsSnapshotUntilEveryWriteSucceeds(quitting: Bool, wantedAgain: Bool) {
        for formatChanged in [false, true] {
            var state = clamped()
            var attempts: [StereoHFP.Command] = []
            let result = state.advance(
                device: pods, wanted: false, profile: call, audio: silent,
                playing: quitting, recording: quitting, now: 1.1, quitting: quitting
            ) { command in
                attempts.append(command)
                return formatChanged ? .formatReleased : .failure
            }
            #expect(result == .unavailable)
            #expect(state.headset == pods)
            let reused = StereoHFP.Headset(output: pods.output, uid: "other", input: pods.input)
            _ = state.advance(device: reused, wanted: false, profile: .music, audio: silent,
                              playing: false, recording: false, now: 1.2, quitting: true) { _ in
                Issue.record("A replacement device must never receive the previous headset's levels")
                return .success
            }
            for success in [false, true] {
                let status = state.advance(
                    device: pods, wanted: wantedAgain, profile: .music, audio: silent,
                    playing: false, recording: false, now: success ? 3 : 2, quitting: false
                ) { command in
                    attempts.append(command)
                    return success ? .success : .failure
                }
                #expect(status == (success ? .disabled : .unavailable))
                #expect(state.headset == (success ? nil : pods))
            }
            let retry: StereoHFP.Command = formatChanged ? .restore(initial) : .release(initial)
            #expect(attempts == [.release(initial), retry, retry])
        }
    }

    @Test func failedSilenceDoesNotPostponeOrLoseRestoration() {
        var state = StereoHFP()
        _ = state.step(device: pods, wanted: true, profile: .music, audio: initial, playing: false, recording: false, now: 0)
        var commands: [StereoHFP.Command] = []
        for time in [1.0, 1.5, 2.2, 2.3] {
            let status = state.advance(
                device: pods, wanted: true, profile: call, audio: silent,
                playing: true, recording: true, now: time, quitting: false
            ) { command in
                commands.append(command)
                return time < 2.3 ? .failure : .success
            }
            #expect(status == (time < 2.3 ? .unavailable : .active))
            #expect(state.restoreDeadline == (time < 2.3 ? 2.2 : nil))
        }
        #expect(commands == [.silence, .silence, .restore(initial), .restore(initial)])
    }

    @Test func interruptedBeforeTheFirstHandsFreeSample() {
        for profile in [call, .unknown, .handsFree(stereo: false)] {
            var state = StereoHFP()
            _ = state.step(device: pods, wanted: true, profile: .music, audio: initial, playing: false, recording: false, now: 0)
            let result = state.step(device: pods, wanted: false, profile: profile, audio: silent, playing: false, recording: false, now: 1)
            #expect(result.1 == .release(initial))
        }
    }

    @Test func restoreAtTheOriginalDeadlineDespiteVolumeNotifications() throws {
        var state = clamped()
        let deadline = try #require(state.restoreDeadline)
        #expect(deadline == 2.2)
        for time in [1.01, 1.2, 2.0, deadline.nextDown, deadline] {
            let result = state.step(device: pods, wanted: true, profile: call, audio: silent, playing: true, recording: true, now: time)
            if time < deadline {
                #expect(result.1 == .silence)
                #expect(state.restoreDeadline == deadline)
            } else {
                #expect(result.1 == .restore(initial))
                #expect(state.restoreDeadline == nil)
            }
        }
    }

    @Test func preserveChangesWhileArmedAndAfterSettling() throws {
        let adjusted = try #require(StereoHFP.Audio(left: 0.3, right: 0.6, mutes: [0: true]))
        var state = StereoHFP()
        for audio in [initial, adjusted] {
            _ = state.step(device: pods, wanted: true, profile: .music, audio: audio, playing: false, recording: false, now: 0)
        }
        for time in [1.0, 1.2, 2.1] {
            let result = state.step(device: pods, wanted: true, profile: call, audio: silent, playing: true, recording: true, now: time)
            #expect(result.1 == .silence)
        }
        let result = state.step(device: pods, wanted: true, profile: call, audio: silent, playing: true, recording: true, now: 2.3)
        #expect(result.1 == .restore(adjusted))
        let release = state.step(device: pods, wanted: false, profile: call, audio: initial, playing: false, recording: false, now: 3)
        #expect(release.1 == .release(initial))
    }

    @Test func zeroVolumeAndEachMuteElementSurviveAnInterruption() throws {
        for mutes: [UInt32: Bool] in [[:], [0: false], [0: true], [1: true, 2: false], [1: false, 2: true], [2: true]] {
            let audio = try #require(StereoHFP.Audio(left: 0, right: 0, mutes: mutes))
            #expect(audio.mutes == mutes)
            var state = StereoHFP()
            _ = state.step(device: pods, wanted: true, profile: .music, audio: audio, playing: false, recording: false, now: 0)
            _ = state.step(device: pods, wanted: true, profile: call, audio: initial, playing: true, recording: true, now: 1)
            let result = state.step(device: pods, wanted: false, profile: call, audio: silent, playing: false, recording: false, now: 2)
            #expect(result.1 == .release(audio))
        }
    }

    @Test func neverChangeUnownedOrReusedDevices() {
        for profile in [StereoHFP.Profile.music, call, .handsFree(stereo: false), .unknown] {
            for wanted in [false, true] {
                var state = StereoHFP()
                let result = state.step(device: pods, wanted: wanted, profile: profile, audio: initial, playing: false, recording: false, now: 0)
                if !wanted || profile != .music {
                    #expect(result.1 == nil)
                    #expect(state.headset == nil)
                }
            }
        }
        var state = clamped()
        let other = StereoHFP.Headset(output: pods.output, uid: "other", input: 99)
        let result = state.step(device: other, wanted: false, profile: call, audio: silent, playing: false, recording: false, now: 1.2)
        #expect(result.1 == nil)
    }

    @Test func onlyArmWhenIdleWithRestorableVolume() {
        #expect(StereoHFP.Audio(left: .nan, right: 1, mutes: [0: false]) == nil)
        #expect(StereoHFP.Audio(left: 1, right: 1.1, mutes: [0: false]) == nil)
        for (playing, recording, audio) in [(false, true, initial), (true, false, initial), (false, false, nil)] {
            var state = StereoHFP()
            let result = state.step(device: pods, wanted: true, profile: .music, audio: audio, playing: playing, recording: recording, now: 0)
            #expect(result.1 == nil)
            #expect(state.headset == nil)
        }
    }
}
