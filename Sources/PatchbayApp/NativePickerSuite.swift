import AppKit
import PatchbayCore

@MainActor
final class NativePickerSuite {
    private let output: URL
    private let visible: Bool
    private let panel = PickerPanel(
        contentRect: NSRect(x: 0, y: 0, width: PickerModel.panelWidth, height: 400),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    private let picker = PickerContentView(headless: false)
    private var model = PickerModel.preview()
    private var actions: [PickerAction] = []

    init(output: URL, visible: Bool) {
        self.output = output
        self.visible = visible
        model.version = formatVersionLabel(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        model.updates = UpdateState(downloadOnly: false)
        model.addFixtureBluetooth(address: PickerModel.fixtureSony, name: "Sony Headphones")
        model.priorities.sort(&model.devices)
        model.selectActiveOutput()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.contentView = picker
        picker.onMsg = { [weak self] message in
            guard let self else { return }
            self.model.update(message)
            self.actions = self.model.takeActions()
            self.render(after: message)
        }
        render()
        panel.makeFirstResponder(picker)
        if visible {
            panel.center()
            panel.orderFrontRegardless()
        } else {
            let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
            panel.setFrameOrigin(NSPoint(x: left - panel.frame.width - 20, y: 0))
            panel.orderBack(nil)
        }
        panel.makeKey()
    }

    private func render(after message: PickerMsg? = nil) {
        picker.render(model, after: message)
        panel.setContentSize(picker.frame.size)
        panel.layoutIfNeeded()
        picker.layoutSubtreeIfNeeded()
    }

    private func views<T: NSView>(_ type: T.Type) -> [T] {
        func descend(_ view: NSView) -> [T] {
            var result: [T] = []
            if let match = view as? T { result.append(match) }
            for child in view.subviews { result.append(contentsOf: descend(child)) }
            return result
        }
        return descend(picker)
    }

    private func label(_ title: String) -> NSTextField? {
        views(NSTextField.self).first { $0.stringValue == title }
    }

    private func row(_ title: String) throws -> NSView {
        guard let row = label(title)?.superview as? HoverRowView else { throw "Missing control \(title)" }
        return row.subviews.first { $0 is PatchbaySwitch } ?? row
    }

    private func device(_ name: String) throws -> DeviceRowView {
        guard let target = model.devices.first(where: { $0.name == name && $0.direction == .output }),
              let row = views(DeviceRowView.self).first(where: { $0.rowKey == deviceKey(target) }) else {
            throw "Missing output \(name)"
        }
        return row
    }

    private func point(_ view: NSView, x: CGFloat = 0.5) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.width * x, y: view.bounds.midY), to: nil)
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws -> NSEvent {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1
        ) else { throw "Could not create a mouse event" }
        return event
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws {
        panel.sendEvent(try mouseEvent(type, at: point, clicks: clicks))
    }

    private func click(_ view: NSView, clicks: Int = 1) throws {
        let location = point(view)
        try mouse(.leftMouseDown, at: location, clicks: clicks)
        try mouse(.leftMouseUp, at: location, clicks: clicks)
    }

    private func drag(from start: NSPoint, to end: NSPoint, clicks: Int = 1) throws {
        try mouse(.leftMouseDown, at: start, clicks: clicks)
        try mouse(.leftMouseDragged, at: end, clicks: clicks)
        try mouse(.leftMouseUp, at: end, clicks: clicks)
    }

    private func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) throws {
        guard let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code
        ) else { throw "Could not create a key event" }
        panel.sendEvent(event)
    }

    private func require(_ result: Bool, _ description: String) throws {
        guard result else { throw description }
        print("Passed \(description)")
    }

    private func capture(_ name: String) throws {
        if visible { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6)) }
        guard renderViewToPNG(picker, url: output.appendingPathComponent(name + ".png")) else {
            throw "Could not capture \(name)"
        }
    }

    func run() throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try require(panel.firstResponder === picker, "picker has keyboard focus")
        try audio()
        try bluetooth()
        try displays()
        try settings()
    }

    func navigationMilliseconds(iterations: Int) throws -> Double {
        let initial = model.selected
        func move(_ index: Int) throws {
            let down = index.isMultiple(of: 2)
            try key(down ? 125 : 126, down ? "\u{f701}" : "\u{f700}")
            guard model.selected == initial + (down ? 1 : 0) else { throw "Navigation did not move the selection" }
        }
        for index in 0..<4 { try move(index) }
        let start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<iterations {
            try autoreleasepool { try move(index) }
        }
        return Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations) / 1_000_000
    }

    private func audio() throws {
        try require(model.controlledDevice(.input)?.id == 4 && model.controlledDevice(.output)?.id == 1, "initial input and output")
        try require(label("⌘− ⌘=") == nil && label("⌘J ⌘K") == nil, "shortcuts initially hidden")
        try click(row("Stereo HFP"))
        try require(model.priorities.stereoHFP, "Stereo HFP switch")
        try capture("airpods-controls")
        let speakers = try device("MacBook Pro Speakers")
        let pods = try device("AirPods Pro")
        try click(speakers)
        try require(model.selectedKey == device("MacBook Pro Speakers").rowKey, "click focuses the speakers")
        try require(speakers.selected && !pods.selected && speakers === device("MacBook Pro Speakers"), "click updates the existing rows")
        try key(126, "\u{f700}")
        try require(pods.selected && !speakers.selected && pods === device("AirPods Pro"), "Up moves the highlight")
        try key(125, "\u{f701}")
        try require(speakers.selected && !pods.selected, "Down moves the highlight back")
        try require(model.controlledDevice(.output)?.id == 1, "click leaves the active output alone")
        try capture("selected-speakers")
        try key(36, "\r")
        try require(model.controlledDevice(.output)?.id == 2, "Return switches output")
        model.markActive(id: 3, direction: .output)
        model.applyPriorities()
        render()
        try require(model.controlledDevice(.output)?.id == 3, "manual mode accepts an external route change")
        try key(17, "t", modifiers: .command)
        try require(model.priorities.automatic && model.controlledDevice(.output)?.id == 1, "priority restores AirPods")
        model.markActive(id: 3, direction: .output)
        model.applyPriorities()
        render()
        try require(model.controlledDevice(.output)?.id == 1, "priority handles a changed default")
        try key(17, "t", modifiers: .command)
        try key(46, "m", modifiers: .command)
        try require(model.outputControls.muted.value == true, "mute shortcut")
        try key(24, "=", modifiers: .command)
        try require(model.outputControls.muted.value == false && model.outputControls.volume.value == 0.7, "volume shortcut")
        try capture("restored-priority")

        try drag(from: point(device("Studio Display")), to: point(device("MacBook Pro Speakers")))
        let outputs = model.visibleDevices.filter { $0.direction == .output }
        try require(outputs.filter { $0.id == 2 || $0.id == 3 }.map(\.id) == [3, 2], "drag changes priority")
        try require(model.controlledDevice(.output)?.id == 1, "drag leaves manual route alone")
        try capture("reordered")
        guard let slider = views(PatchbaySlider.self).last else { throw "Missing output slider" }
        try drag(from: point(slider, x: 0.7), to: point(slider))
        try require(model.outputControls.volume.value == 0.5, "drag changes output volume")
        try changeOutputDuringDrag()
        try key(55, "", modifiers: .command, type: .flagsChanged)
        guard let deadline = model.shortcutDeadline else { throw "No shortcut deadline" }
        model.update(.tick(deadline))
        render()
        try require(label("⌘− ⌘=") != nil, "holding Command shows shortcuts")
        try capture("shortcuts-held")
        try key(55, "", type: .flagsChanged)
        try require(!model.showShortcuts && label("⌘− ⌘=") == nil, "releasing Command hides shortcuts")
        try click(row("Settings"))
        try click(row("Skip built-in mic when lid is closed"))
        try click(row("Settings"))
        model.lidClosed = true
        model.applyPriorities()
        render()
        try require(model.controlledDevice(.input)?.id == 5 && label("Lid closed") != nil, "lid change selects an available input")
        try capture("lid-closed")
        model.lidClosed = false
        model.applyPriorities()
        render()
        try require(model.controlledDevice(.input)?.id == 5 && label("Lid closed") == nil, "opening the lid preserves the manual input")
    }

    private func changeOutputDuringDrag() throws {
        let original = model
        defer {
            model = original
            render()
        }
        guard let slider = views(PatchbaySlider.self).last else { throw "Missing output slider" }
        let end = point(slider, x: 0.9)
        try mouse(.leftMouseDown, at: point(slider, x: 0.6))
        render()
        try require(slider === views(PatchbaySlider.self).last, "refresh keeps a drag on the same output")
        model.markActive(id: 2, direction: .output)
        model.outputControls = Controls(volume: .known(0.25), muted: .known(false))
        render()
        try require(slider.superview == nil, "changing the output ends the original drag")
        slider.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end))
        try require(model.outputControls.volume.value == 0.25, "the detached slider ignores drag callbacks")
        slider.mouseUp(with: try mouseEvent(.leftMouseUp, at: end))
        try require(model.outputControls.volume.value == 0.25, "the detached slider ignores mouse-up callbacks")
        try mouse(.leftMouseDragged, at: end)
        try mouse(.leftMouseUp, at: end)
        try require(model.outputControls.volume.value == 0.25, "stale events leave the new output volume alone")
        guard let replacement = views(PatchbaySlider.self).last else { throw "Missing replacement slider" }
        try drag(from: point(replacement, x: 0.25), to: point(replacement))
        try require(model.outputControls.volume.value == 0.5, "a fresh drag controls the new output")
    }

    private func bluetooth() throws {
        try drag(from: point(device("Sony Headphones")), to: point(device("Studio Display")), clicks: 2)
        try require(model.devices.allSatisfy { model.bluetooth.status(for: $0) == .idle }, "drag does not request Bluetooth")
        try click(device("Sony Headphones"))
        try require(!requested(.connect(.output)), "first click does not connect")
        try click(device("Sony Headphones"), clicks: 2)
        try require(requested(.connect(.output)) && label("Connecting…") != nil, "double-click requests Bluetooth")
        try capture("connecting")
        setConnected(true)
        try require(model.controlledDevice(.output)?.id == 1 && label("Connecting…") == nil, "connecting leaves the route alone")
        guard let gated = try device("Sony Headphones").onContextMenu?() else { throw "Missing device menu" }
        try require(gated.item(withTitle: "Move Up") != nil && gated.item(withTitle: "Disconnect") == nil, "disconnect is hidden by default")
        try click(row("Settings"))
        try click(row("Bluetooth disconnection"))
        try click(row("Settings"))
        guard let menu = try device("Sony Headphones").onContextMenu?(),
              let index = menu.items.firstIndex(where: { $0.title == "Disconnect" }) else {
            throw "Missing Bluetooth menu item"
        }
        menu.performActionForItem(at: index)
        try require(requested(.disconnect) && label("Disconnecting…") != nil, "menu requests Bluetooth disconnection")
        setConnected(false)
        try require(label("Disconnecting…") == nil, "disconnection clears the pending label")
        try click(device("Sony Headphones"))
        try key(36, "\r")
        try require(requested(.connect(.output)) && label("Connecting…") != nil, "Return requests Bluetooth")
        setConnected(true)
        try require(model.controlledDevice(.output)?.id == 1 && model.selectedKey == device("Sony Headphones").rowKey, "Return connects before switching")
        try key(36, "\r")
        try require(model.controlledDevice(.output)?.name == "Sony Headphones", "Return selects connected device")
        try capture("connected")
    }

    private func requested(_ action: BtAction) -> Bool {
        actions.contains {
            guard case .connectBluetooth(let address, let request) = $0 else { return false }
            return address == PickerModel.fixtureSony && request.action == action
        }
    }

    private func setConnected(_ connected: Bool) {
        for index in model.devices.indices where model.devices[index].name == "Sony Headphones" {
            model.devices[index].available = connected
            model.devices[index].canBeDefault = connected
        }
        model.bluetooth.observe(model.devices)
        render()
    }

    private func displays() throws {
        try click(row("Audio"))
        try require(!model.priorities.audioOpen, "close Audio")
        try click(row("Displays"))
        try require(model.priorities.displaysOpen, "open Displays")
        guard let brightness = views(PatchbaySlider.self).first else { throw "Missing display slider" }
        try drag(from: point(brightness, x: 0.64), to: point(brightness))
        try require(model.displays.level(uuid: "studio") == 0.5 && !model.displays.levels[0].previewing, "drag commits brightness")
        guard let trigger = views(ResolutionTriggerView.self).first,
              let menu = trigger.menuBuilder?(),
              let index = menu.items.firstIndex(where: { $0.title.contains("3360") }) else {
            throw "Missing resolution menu item"
        }
        menu.performActionForItem(at: index)
        try require(model.displays.screen(uuid: "studio")?.modes.current?.resolution.width == 3360, "apply a resolution")
        try capture("display-resolution")
        try click(row("Displays"))
    }

    private func settings() throws {
        try key(43, ",", modifiers: .command)
        try require(model.settingsOpen, "Settings shortcut")
        guard let opacity = views(PatchbaySlider.self).first else { throw "Missing opacity slider" }
        try drag(from: point(opacity), to: point(opacity, x: 0.75))
        try require(model.previewOpacity == nil && model.priorities.panelOpacityOffset != PanelOpacity(), "drag commits opacity")
        try click(row("Hardware keys control the display"))
        try click(row("Allow in System Settings"))
        try require(model.keyAccess == .active && label("Allow in System Settings") == nil, "fixture Accessibility grant")
        try click(row("Install updates automatically"))
        try require(!model.priorities.autoUpdate, "disable automatic updates")
        try click(row("Check for Updates"))
        try require(actions.contains(.update(.check(1))), "manual update request")
        model.updateProgress(.downloading, request: 1)
        model.updateProgress(.ready("1.2.0"), request: 1)
        render()
        try require(label(model.version) != nil, "bundle version in Settings")
        print(model.version)
        try click(row("Keyboard Shortcuts"))
        try require(model.shortcutsOpen && label("⌘J ⌘K") != nil, "keyboard shortcut reference")
        try capture("settings-version")
        try click(row("Restart to Update"))
        try require(actions.contains(.update(.install)), "request restart without installing anything")
        try key(53, "\u{1b}")
        try require(model.shown && !model.settingsOpen, "first Escape closes Settings")
        try key(53, "\u{1b}")
        try require(!model.shown && actions.contains(.dismissWindow), "second Escape closes the picker")
    }
}
