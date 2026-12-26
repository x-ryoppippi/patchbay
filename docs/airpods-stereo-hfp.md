# AirPods Stereo HFP

**Stereo HFP** keeps compatible AirPods playing 48 kHz stereo while their microphone is in use. It is an experimental feature and is off by default.

## Why calls sound worse

Bluetooth headphones use two different connections. For listening, they use A2DP, which carries high-quality stereo but has no microphone channel. As soon as an app opens the AirPods’ microphone, macOS switches to the Hands-Free Profile (HFP), which carries the microphone but traditionally sends low-rate mono audio back to your ears. That is why music and the other people on a call sound flat as soon as you unmute.

Recent AirPods and macOS versions also support a stereo form of HFP at 48 kHz. macOS does not offer a switch for it. Patchbay turns it on through the private Bluetooth audio selector documented by [Airband](https://tangled.org/kaeden.codes/airband). Kaeden, Airband’s author, [showed 48 kHz Stereo HFP on AirPods](https://x.com/kaeden_dev/status/2128662832321605728) in a post on X.

## Using it

1. Choose compatible AirPods as your output. The **Stereo HFP** toggle appears under their row only when the AirPods report support for it.
2. Turn on the toggle.
3. Choose the AirPods as your input, pause playback and leave the microphone idle. Patchbay only prepares the headset when its microphone is selected or in use. The status under the toggle reads **Waiting for AirPods microphone** while it waits.
4. Start the call. When the call app opens the microphone, the AirPods switch to Stereo HFP. The status disappears once the audio runs at 48 kHz stereo.

The status explains what Patchbay is waiting for, for example **Waiting for playback pause**. If the AirPods do not reach 48 kHz, the status says the connected output does not offer Stereo HFP.

## Volume during the switch

Changing Bluetooth profile can briefly play audio at an unexpected level. While the AirPods change profile, Patchbay holds both channels silent for just over a second and then restores the volume you had.

## Turning it off

Turn off the toggle. If Patchbay silenced the AirPods during a switch, it restores their volume and mute state immediately. It waits until playback and the microphone are idle before returning the AirPods to their normal mode. It also releases the AirPods when you choose another output or quit Patchbay.

If macOS cannot restore the audio settings, Patchbay keeps the original levels and mute settings for each channel and tries again. A failed restore cancels quitting or restarting for an update. Once the AirPods are ready, quit again or choose **Restart to Update** in Settings. Patchbay keeps the verified download for that retry.

## Limits

- Patchbay manages only the AirPods that are the current macOS output.
- Availability depends on the AirPods model, their firmware and the macOS Bluetooth stack. Patchbay offers the toggle only when the AirPods report support.
- The feature relies on a private interface that a macOS update could change or remove. If the toggle stops working, turn it off.
