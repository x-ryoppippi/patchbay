import Foundation

package struct StereoHFP: Sendable {
    package struct Headset: Equatable, Sendable {
        package let output: UInt32
        package let uid: String
        package let input: UInt32

        package init(output: UInt32, uid: String, input: UInt32) {
            self.output = output
            self.uid = uid
            self.input = input
        }
    }

    package struct Audio: Equatable, Sendable {
        package let left: Float
        package let right: Float
        package let mutes: [UInt32: Bool]

        package init?(left: Float, right: Float, mutes: [UInt32: Bool]) {
            guard (0...1).contains(left), (0...1).contains(right) else { return nil }
            self.left = left
            self.right = right
            self.mutes = mutes
        }
    }

    package enum Profile: Equatable, Sendable {
        case music, handsFree(stereo: Bool), unknown
    }

    package enum Command: Equatable, Sendable {
        case arm
        case silence
        case restore(Audio)
        case release(Audio?)
    }

    package enum Completion: Sendable {
        case success, failure, formatReleased
    }

    package private(set) var headset: Headset?
    private var saved: Audio?
    private var pendingRelease: Command?
    package private(set) var restoreDeadline: TimeInterval?
    private var settled = false

    package init() {}

    package mutating func advance(
        device: Headset, wanted: Bool, profile: Profile, audio: Audio?,
        playing: Bool, recording: Bool, now: TimeInterval, quitting: Bool,
        perform: (Command) -> Completion
    ) -> AirPodsStatus {
        var next = self
        let (status, command) = next.step(
            device: device, wanted: wanted, profile: profile, audio: audio,
            playing: playing, recording: recording, now: now, quitting: quitting
        )
        if let command {
            let completion = perform(command)
            guard completion == .success else {
                switch command {
                case .release(let audio):
                    if completion == .formatReleased, let audio {
                        pendingRelease = .restore(audio)
                    } else {
                        pendingRelease = command
                    }
                case .silence:
                    // A failed write can leave one channel silent.
                    restoreDeadline = next.restoreDeadline
                case .arm, .restore:
                    break
                }
                return .unavailable
            }
        }
        self = next
        return status
    }

    mutating func step(
        device: Headset, wanted: Bool, profile: Profile, audio: Audio?,
        playing: Bool, recording: Bool, now: TimeInterval, quitting: Bool = false
    ) -> (AirPodsStatus, Command?) {
        let waiting: AirPodsStatus? = playing ? .waitingForPlaybackPause : recording ? .waitingForMicrophonePause : nil
        if let headset, let saved {
            guard device == headset else { return (.unavailable, nil) }
            if let pendingRelease {
                self = Self()
                return (.disabled, pendingRelease)
            }
            if !wanted || quitting {
                if !quitting, let waiting {
                    if restoreDeadline != nil {
                        restoreDeadline = nil
                        settled = true
                        return (waiting, .restore(saved))
                    }
                    return (waiting, nil)
                }
                let restore: Audio?
                if restoreDeadline != nil {
                    restore = saved
                } else if profile == .music {
                    restore = nil
                } else {
                    restore = settled ? audio ?? saved : saved
                }
                self = Self()
                return (.disabled, .release(restore))
            }
            switch profile {
            case .music:
                settled = false
                if restoreDeadline != nil {
                    restoreDeadline = nil
                    return (.armed, .restore(saved))
                }
                if let audio { self.saved = audio }
                return (.armed, nil)
            case .handsFree(let stereo):
                let status: AirPodsStatus = stereo ? .active : .unavailable
                if settled { return (status, nil) }
                if let restoreDeadline, now >= restoreDeadline {
                    self.restoreDeadline = nil
                    settled = true
                    return (status, .restore(saved))
                }
                if restoreDeadline == nil { restoreDeadline = now + 1.2 }
                return (.stabilizing, .silence)
            case .unknown:
                if restoreDeadline != nil {
                    restoreDeadline = nil
                    settled = true
                    return (.unavailable, .restore(saved))
                }
                return (.unavailable, nil)
            }
        }
        guard wanted, !quitting else { return (.armed, nil) }
        guard profile == .music else {
            return (profile == .handsFree(stereo: true) ? .active : .unavailable, nil)
        }
        if let waiting { return (waiting, nil) }
        guard let audio else { return (.unavailable, nil) }
        headset = device
        saved = audio
        return (.armed, .arm)
    }
}
