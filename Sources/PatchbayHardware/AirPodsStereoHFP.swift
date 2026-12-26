// Copyright (c) 2026 Kaeden Murphy (Adapted from Airband, MIT)
import CoreAudio
import Foundation
import PatchbayCore

final class AirPodsStereoHFP: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ryoppippi.patchbay.stereo-hfp")
    private var state = StereoHFP()
    private var enabled = false
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let outputScope = kAudioObjectPropertyScopeOutput

    func step(enabled: Bool) -> (UInt32, String)? {
        queue.sync {
            self.enabled = enabled
            return advance()
        }
    }

    func stop() -> Bool {
        queue.sync {
            enabled = false
            _ = advance(quitting: true)
            return state.headset == nil
        }
    }

    private func advance(quitting: Bool = false) -> (UInt32, String)? {
        guard enabled || state.headset != nil else { return nil }
        let output = enabled ? number(system, kAudioHardwarePropertyDefaultOutputDevice) : nil
        let candidate = output.flatMap(headset)
        guard let device = state.headset ?? candidate else {
            return output.map { ($0, AirPodsStatus.unavailable.label) }
        }
        let id = device.output
        let uid = getAudioStringProperty(id, selector: kAudioDevicePropertyDeviceUID)
        if uid == nil {
            guard let devices: [AudioObjectID] = getAudioArrayProperty(system, selector: kAudioHardwarePropertyDevices),
                  !devices.contains(id) else { return nil }
        }
        guard uid == device.uid else {
            stopListening(id)
            state = StereoHFP()
            return nil
        }
        let playing = number(id, kAudioDevicePropertyDeviceIsRunningSomewhere)
        let recording = audioDeviceIsAlive(device.input) ? number(device.input, kAudioDevicePropertyDeviceIsRunningSomewhere) : 0
        let selected = number(system, kAudioHardwarePropertyDefaultInputDevice) == device.input
        let profile = currentProfile(id)
        let audio = readAudio(id)
        let stable = currentProfile(id) == profile
        let wanted = device == candidate && (selected || recording == 1)
        guard stable || !wanted, audioDeviceMatchesUID(id, uid: device.uid) else { return nil }
        let previousDeadline = state.restoreDeadline
        let status = state.advance(
            device: device, wanted: wanted, profile: stable ? profile : .unknown,
            audio: stable ? audio : nil, playing: playing != 0, recording: recording != 0,
            now: ProcessInfo.processInfo.systemUptime, quitting: quitting
        ) { command in
            perform(command, on: device)
        }
        if state.headset == nil { stopListening(id) }
        if let deadline = state.restoreDeadline, previousDeadline != deadline {
            let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, state.headset == device, state.restoreDeadline == deadline else { return }
                _ = advance()
            }
        }
        guard id == output else { return nil }
        return (id, status == .disabled ? AirPodsStatus.armed.label : status.label)
    }

    private func perform(_ command: StereoHFP.Command, on device: StereoHFP.Headset) -> StereoHFP.Completion {
        let id = device.output
        guard audioDeviceMatchesUID(id, uid: device.uid) else { return .failure }
        switch command {
        case .arm:
            listen(to: id)
            guard setBluetoothFormat(id, format: 1) else { return .failure }
        case .silence:
            guard case .handsFree = currentProfile(id) else { return .failure }
            return Self.silence(volumeAddresses(id), read: { readLevel(id, $0) }, write: {
                setAudioProperty(id, address: $0, value: Float(0)) == noErr
            })
        case .restore(let audio):
            return restore(device, audio: audio) ? .success : .failure
        case .release(let audio):
            let released = setBluetoothFormat(id, format: 0)
            if let audio {
                if released {
                    let deadline = ProcessInfo.processInfo.systemUptime + 1.5
                    while currentProfile(id) != .music && ProcessInfo.processInfo.systemUptime < deadline {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                guard restore(device, audio: audio) else { return released ? .formatReleased : .failure }
            }
            guard released else { return .failure }
        }
        return .success
    }

    static func silence(
        _ addresses: [AudioObjectPropertyAddress],
        read: (AudioObjectPropertyAddress) -> Float?,
        write: (AudioObjectPropertyAddress) -> Bool
    ) -> StereoHFP.Completion {
        let levels = addresses.compactMap(read)
        guard !levels.isEmpty, levels.count == addresses.count, levels.allSatisfy({ (0...1).contains($0) }) else { return .failure }
        var success = true
        for (address, level) in zip(addresses, levels) where level > 0.002 {
            if !write(address) { success = false }
        }
        return success ? .success : .failure
    }

    private func listen(to id: AudioObjectID) {
        var addresses = volumeAddresses(id) + muteAddresses(id)
        addresses.append(AudioObjectPropertyAddress(
            mSelector: kCurrentProfile, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        ))
        for var address in addresses {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, self.state.headset?.output == id else { return }
                _ = self.advance()
            }
            if AudioObjectAddPropertyListenerBlock(id, &address, queue, block) == noErr {
                listeners.append((address, block))
            }
        }
    }

    private func stopListening(_ id: AudioObjectID) {
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(id, &address, queue, block)
        }
        listeners.removeAll()
    }

    private func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        getAudioProperty(id, selector: selector, defaultValue: UInt32(0))
    }

    private func headset(_ id: AudioObjectID) -> StereoHFP.Headset? {
        let format = AudioObjectPropertyAddress(mSelector: kBluetoothFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard id != 0, audioDeviceIsAlive(id),
              number(id, kStereoHFPSupported) == 1, number(id, kStereoHFPAllowed) == 1,
              isAudioPropertySettable(id, address: format),
              let uid = getAudioStringProperty(id, selector: kAudioDevicePropertyDeviceUID),
              isBluetoothAudioDevice(transport: number(id, kAudioDevicePropertyTransportType), uid: uid) else { return nil }
        let related: [AudioObjectID] = getAudioArrayProperty(id, selector: kAudioDevicePropertyRelatedDevices) ?? []
        var inputs = related + [id]
        if let address = addressFromAudioUID(uid),
           let all: [AudioObjectID] = getAudioArrayProperty(system, selector: kAudioHardwarePropertyDevices) {
            inputs += all.filter { other in
                guard let otherUID = getAudioStringProperty(other, selector: kAudioDevicePropertyDeviceUID) else { return false }
                return addressFromAudioUID(otherUID) == address
            }
        }
        guard let input = inputs.first(where: {
            audioDeviceIsAlive($0) && audioDeviceHasStreams($0, scope: kAudioObjectPropertyScopeInput)
                && isBluetoothAudioDevice(
                    transport: number($0, kAudioDevicePropertyTransportType),
                    uid: getAudioStringProperty($0, selector: kAudioDevicePropertyDeviceUID)
                )
        }) else { return nil }
        return .init(output: id, uid: uid, input: input)
    }

    private func currentProfile(_ id: AudioObjectID) -> StereoHFP.Profile {
        switch number(id, kCurrentProfile) {
        case kA2DPProfile: return .music
        case kStereoHFPProfile:
            let rate = getAudioProperty(id, selector: kAudioDevicePropertyNominalSampleRate, defaultValue: Double(0)) ?? 0
            return .handsFree(stereo: abs(rate - 48_000) <= 0.5)
        default: return .unknown
        }
    }

    private func volumeAddresses(_ id: AudioObjectID) -> [AudioObjectPropertyAddress] {
        let channels = [UInt32(1), UInt32(2)].map {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: outputScope, mElement: $0)
        }
        if channels.allSatisfy({ isAudioPropertySettable(id, address: $0) }) { return channels }
        return writableVolumeAddresses(id, scope: outputScope).filter { $0.mElement == kAudioObjectPropertyElementMain }
    }

    private func muteAddresses(_ id: AudioObjectID) -> [AudioObjectPropertyAddress] {
        writableMuteElements(id, scope: outputScope).map {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: outputScope, mElement: $0)
        }
    }

    private func readLevel(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Float? {
        getAudioProperty(id, selector: address.mSelector, scope: outputScope, element: address.mElement, defaultValue: Float(0))
    }

    private func readAudio(_ id: AudioObjectID) -> StereoHFP.Audio? {
        let addresses = volumeAddresses(id)
        let levels = addresses.compactMap { readLevel(id, $0) }
        guard levels.count == addresses.count, let left = levels.first, let right = levels.last else { return nil }
        var mutes: [AudioObjectPropertyElement: Bool] = [:]
        for address in muteAddresses(id) {
            guard let value = getAudioProperty(id, selector: address.mSelector, scope: outputScope, element: address.mElement, defaultValue: UInt32(0)) else { return nil }
            mutes[address.mElement] = value != 0
        }
        return .init(left: left, right: right, mutes: mutes)
    }

    private func restore(_ device: StereoHFP.Headset, audio: StereoHFP.Audio) -> Bool {
        let id = device.output
        guard audioDeviceMatchesUID(id, uid: device.uid) else { return false }
        let addresses = volumeAddresses(id)
        guard !addresses.isEmpty else { return false }
        let levels = addresses.count == 2 ? [audio.left, audio.right] : [(audio.left + audio.right) / 2]
        var ok = true
        for (address, level) in zip(addresses, levels) where readLevel(id, address) != level {
            if setAudioProperty(id, address: address, value: level) != noErr { ok = false }
        }
        for (element, muted) in audio.mutes {
            let address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: outputScope, mElement: element)
            let value: UInt32 = muted ? 1 : 0
            let current = getAudioProperty(id, selector: address.mSelector, scope: outputScope, element: element, defaultValue: UInt32(0))
            if current != value, setAudioProperty(id, address: address, value: value) != noErr { ok = false }
        }
        return ok
    }

    private func setBluetoothFormat(_ id: AudioObjectID, format: Int32) -> Bool {
        let dict: CFDictionary = ["kBluetoothAudioDevicePropertyFormat": NSNumber(value: format)] as CFDictionary
        let addr = AudioObjectPropertyAddress(mSelector: kBluetoothFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return withExtendedLifetime(dict) {
            setAudioProperty(id, address: addr, value: Unmanaged.passUnretained(dict)) == noErr
        }
    }
}
