# Keeping the picker responsive

## Input and drawing

[AppController](../Sources/PatchbayApp/AppController.swift) handles AppKit events
on the main actor. Opening the picker draws the last known device state immediately
and requests a fresh snapshot in the background.

Moving the selection changes the highlights of the old and new device rows. It
leaves the other rows, display controls and settings in place. During a drag,
the control that received the mouse-down event stays attached until mouse-up.
Structural changes such as expanding a section rebuild the contents. The
[picker](../Sources/PatchbayApp/PickerView.swift) reuses configured SF Symbols
by name, size, weight and colour. The panel keeps its frame when the content
size stays the same.

## Hardware workers

CoreAudio enumeration and route writes run on the audio queue. Bluetooth
connections, display operations and activity detection each have their own
serial queue. The hardware key tap consults a snapshot of the available controls
and forwards actions without waiting for a monitor to respond.

Each [refresh gate](../Sources/PatchbayCore/Platform.swift) admits one read at
a time. A timer tick during a read adds no work. A burst of change notifications
during that read requests one fresh snapshot when it finishes. An intervening
volume, mute or route choice also invalidates an older audio read. The
[picker model](../Sources/PatchbayCore/PickerModel.swift) compares the controls
and lid state as well as the devices before asking the view to update.

While a volume write waits on the audio queue, dragging the same slider replaces
its pending value. Once the worker takes that value, subsequent changes queue a
new write. A mute command or route change ends the sequence so a later volume
change cannot overtake it.

While Displays is open, brightness and resolution share one snapshot of online
displays. The [display backend](../Sources/PatchbayHardware/DisplayBackendMac.swift)
runs `m1ddc display list` once for that snapshot when an external display is
online. With just the built-in screen, it skips the helper. Reads and writes can still
take as long as the monitor takes to reply. The
[display panel](../Sources/PatchbayCore/DisplayPanel.swift) keeps at most one
brightness write in flight per display, retains the latest requested level and
rejects responses from a previous session.

## Measuring changes

```nu
just build
./result/Contents/MacOS/patchbay --bench
./scripts/swift.nu test --filter RefreshTests
just e2e result
```

The release benchmark uses fixtures and reports milliseconds per iteration
after four warm-up iterations. Each measurement covers 100 iterations.

- `appkit_render_avg_ms` rebuilds the headless overview from the same model.
- `appkit_navigation_avg_ms` sends alternating Down and Up key events through
  an off-screen AppKit panel, checks the selection and lays out the picker.

Repeat the benchmark with the same build configuration and machine. Compare
medians across runs. These measurements exclude launch, on-screen presentation
and hardware latency. The native E2E suite checks that navigating preserves the
row views and that drags, shortcuts and section changes still work.

For incremental build timings, warm both configurations first. Run
`./scripts/swift.nu test` followed by `./scripts/swift.nu build -c release`.
The wrapper keeps test artefacts in `.build/tests`. Passing
`--scratch-path .build` to the test command lets you measure the cost of sharing
the build directory with the release configuration.

## AudioPriorityBar's refresh path

This comparison follows the source paths in Patchbay and AudioPriorityBar's
[reviewed main revision](https://github.com/tobi/AudioPriorityBar/tree/ffb762a82f7f7e1b294dc9b18a8454149dec890a).
A latency comparison would require profiling both apps on the same hardware.

AudioPriorityBar supplies one `@MainActor` `AudioManager` with 16 `@Published`
properties to its SwiftUI `MenuBarExtra` in `.window` style. The panel root observes
that object and builds the device sections. The volume slider and device rows observe
it too. A volume or mute publication can invalidate those observers, including the
panel root. SwiftUI can still reconcile the resulting views by identity, and the
device list provides explicit row IDs. The publication tells us which views can be
invalidated. Frame layout and drawing costs would require measurement.
[App and model](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L4-L16),
[published fields](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L72-L89),
[panel](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Views/MenuBarView.swift#L5-L80),
[volume slider](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Views/MenuBarView.swift#L205-L219),
[list and row](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Views/DeviceListView.swift#L22-L86).

The service registers the same listener block on `DispatchQueue.main` for the
device list, default input and default output. The block schedules a `Task { @MainActor in … }`
through the manager's callback and synchronously replaces the per-device mute and
volume registrations on the main queue. The task calls `refreshDevices()`, which
enumerates device IDs, probes each for input and output streams, reads metadata for
the matching directions and rebuilds the published lists. Each delivered callback
takes the same path, so a route change that produces several callbacks can repeat
the work. A slow synchronous CoreAudio call can delay UI handling while it runs.
[System listeners](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Services/AudioDeviceService.swift#L231-L277),
[registration replacement](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Services/AudioDeviceService.swift#L280-L385),
[main-actor handler](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L412-L435),
[list refresh](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L189-L245),
[enumeration](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Services/AudioDeviceService.swift#L13-L57),
[device probes](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/Services/AudioDeviceService.swift#L435-L465).

Mute and volume notifications have their own main-queue block. They schedule a
main-actor refresh of mute status and output volume. Edit mode, visibility and
category changes call `refreshDevices()` directly. Reordering moves the existing
array in memory, and speaker/headphone and custom mode changes update mode and
may apply priorities. Those paths can still lead to a later full refresh if they
change a default device and CoreAudio delivers a notification.
[Control refresh](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L100-L131),
[control callback](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L176-L187),
[settings handlers](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L247-L325),
[reordering and route writes](https://github.com/tobi/AudioPriorityBar/blob/ffb762a82f7f7e1b294dc9b18a8454149dec890a/AudioPriorityBar/AudioPriorityBarApp.swift#L353-L410).
