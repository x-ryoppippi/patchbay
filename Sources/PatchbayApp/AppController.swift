import AppKit
import PatchbayCore
import PatchbayHardware

@MainActor
final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppController: NSObject, NSWindowDelegate, NSApplicationDelegate {
    private let audio = CoreAudioBackend()
    private let bluetooth = IOBluetoothBackend()
    private let display: DisplayBackendMac
    private let system = SystemBackendMac()
    private let mediaKeys = MediaKeyController()
    private let tray = TrayController()
    private var priorityFile: PriorityFile
    private var model: PickerModel

    private let audioQueue = DispatchQueue(label: "com.ryoppippi.patchbay.audio")
    private let bluetoothQueue = DispatchQueue(label: "com.ryoppippi.patchbay.bluetooth")
    private let displayQueue = DispatchQueue(label: "com.ryoppippi.patchbay.display")
    private let activityQueue = DispatchQueue(label: "com.ryoppippi.patchbay.activity")

    private let panel: PickerPanel
    private let pickerView: PickerContentView
    private let hudPanel: NSPanel
    private let hudView: ActivityHUDView
    private var hudPopup = ActivityPopup()
    private var hudHideTimer: Timer?
    private var shortcutTimer: Timer?
    private var activityTimer: Timer?
    private var displayTimer: Timer?
    private var previousRoutes: [ActiveRoute] = []
    private var audioRefresh = RefreshGate()
    private var queuedVolume: VolumeWrite?
    private var displayRefresh = RefreshGate()
    private var activityRefresh = RefreshGate()
    private var mediaKeyRefresh = RefreshGate()
    private var updater: AppUpdater?
    private var updateTimer: Timer?
    private var updateTask: Task<Void, Never>?
    private var stagedUpdate: AppUpdater.StagedUpdate?
    private var restartToUpdate = false
    private var terminating = false

    override init() {
        let dir = SystemBackendMac.settingsDirectory()
        self.display = DisplayBackendMac(ddcAudioURL: dir?.appendingPathComponent("ddc-audio.json"))
        let (file, priorities) = PriorityFile.load(url: dir?.appendingPathComponent("priorities.json"))
        self.priorityFile = file
        var initial = PickerModel()
        initial.version = system.versionLabel()
        initial.priorities = priorities
        initial.priorityError = file.loadError
        initial.loginItemStatus = system.loginItemStatus()
        initial.appearance = system.appearance()
        initial.displays = .live()
        initial.live = true
        self.model = initial

        self.pickerView = PickerContentView(headless: false)
        self.panel = PickerPanel(
            contentRect: NSRect(x: 0, y: 0, width: PickerModel.panelWidth, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.hudView = ActivityHUDView(headless: false)
        self.hudPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: PickerModel.activityWidth, height: 59),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()
        configureWindows()
        configureCallbacks()
        startBackgroundWatchers()
        startUpdater()
        scheduleAudioRefresh()
    }

    private func configureWindows() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = pickerView
        panel.delegate = self

        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = true
        hudPanel.level = .statusBar
        hudPanel.ignoresMouseEvents = true
        hudPanel.isReleasedWhenClosed = false
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hudPanel.contentView = hudView
    }

    private func configureCallbacks() {
        pickerView.onMsg = { [weak self] msg in
            self?.dispatch(msg)
        }
        tray.onToggle = { [weak self] click in
            guard let self else { return }
            self.model.togglePanel(click: click)
            self.processActions()
        }
        tray.onOpen = { [weak self] in
            self?.openPicker(click: nil)
        }
        tray.onQuit = {
            NSApp.terminate(nil)
        }
        mediaKeys.setCallbacks(
            onAction: { [weak self] action in
                DispatchQueue.main.async { self?.handleMediaKeyAction(action) }
            },
            onAccessChange: { [weak self] access in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.model.keyAccess = access
                    if self.model.shown { self.renderPicker() }
                }
            }
        )
    }

    private func startBackgroundWatchers() {
        audio.startWatching { [weak self] in
            DispatchQueue.main.async {
                self?.scheduleAudioRefresh()
                self?.pollActivity()
            }
        }
        display.startWatching(
            onDisplayChange: { [weak self] beginning in
                self?.mediaKeys.setReconfiguring(beginning)
                if !beginning {
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.refreshMediaKeyGate()
                        if self.model.shown && self.model.priorities.displaysOpen {
                            self.requestDisplayRefresh(session: self.model.displays.session)
                        }
                    }
                }
            },
            onLidChange: { [weak self] in
                DispatchQueue.main.async { self?.scheduleAudioRefresh() }
            }
        )
        if model.priorities.hardwareKeys {
            model.keyAccess = mediaKeys.setWanted(true, prompt: false)
        }
        activityTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollActivity(periodic: true) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        updateTask?.cancel()
        updateTimer?.invalidate()
        Task {
            let restored = await withCheckedContinuation { continuation in
                activityQueue.async { [audio] in
                    continuation.resume(returning: audio.releaseAirPods())
                }
            }
            guard restored else {
                cancelTermination("Could not restore AirPods audio. Try quitting again.")
                return
            }
            if let staged = stagedUpdate {
                stagedUpdate = nil
                do {
                    try await Task.detached { [restartToUpdate] in
                        try staged.install(relaunch: restartToUpdate)
                    }.value
                } catch {
                    if restartToUpdate {
                        cancelTermination(Self.updateMessage(error))
                        return
                    }
                }
            }
            activityTimer?.invalidate()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func cancelTermination(_ message: String) {
        terminating = false
        restartToUpdate = false
        switch model.updates?.status {
        case .installing, .checking, .downloading:
            stagedUpdate = nil
            model.updates?.installationFailed(message)
        default: break
        }
        scheduleUpdates()
        NSApp.reply(toApplicationShouldTerminate: false)
        if !model.shown { openPicker(click: nil) }
        model.problem = message
        renderPicker()
    }

    private func startUpdater() {
        Task { [weak self] in
            let installed = await Task.detached(priority: .utility) { AppUpdater.current() }.value
            guard let self, !terminating, let installed else { return }
            updater = installed
            model.updates = UpdateState(downloadOnly: installed.downloadOnly)
            scheduleUpdates()
            if model.shown { renderPicker() }
        }
    }

    private func scheduleUpdates() {
        updateTimer?.invalidate()
        guard model.priorities.autoUpdate, updater != nil else { return }
        let timer = Timer(fire: Date(timeIntervalSinceNow: 60), interval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.terminating else { return }
                self.model.checkForUpdates(automatically: true)
                self.processActions()
                if self.model.shown { self.renderPicker() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
    }

    private static func updateMessage(_ error: Error) -> String {
        if let message = error as? String { return message }
        return error is URLError ? "Cannot reach GitHub" : "Update failed"
    }

    private func handleUpdate(_ effect: UpdateEffect) {
        guard let updater, !terminating else { return }
        switch effect {
        case .schedule:
            scheduleUpdates()
        case .discard:
            updateTask?.cancel()
            stagedUpdate = nil
        case .check(let request):
            updateTask = Task { [weak self] in
                guard let self else { return }
                do {
                    guard let feed = try await updater.check() else {
                        updateProgress(.current, request: request)
                        return
                    }
                    guard model.updates?.accepts(request) == true, !terminating else { return }
                    if updater.downloadOnly {
                        updateProgress(.download(feed.url), request: request)
                        return
                    }
                    updateProgress(.downloading, request: request)
                    let staged = try await updater.stage(feed)
                    guard model.updates?.accepts(request) == true, !terminating else { return }
                    stagedUpdate = staged
                    updateProgress(.ready(feed.version), request: request)
                } catch {
                    updateProgress(.failed(Self.updateMessage(error)), request: request)
                }
            }
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .install:
            guard stagedUpdate != nil else { return }
            restartToUpdate = true
            NSApp.terminate(nil)
        }
    }

    private func updateProgress(_ status: UpdateStatus, request: UInt64) {
        guard !terminating, model.updates?.accepts(request) == true else { return }
        model.updateProgress(status, request: request)
        processActions()
        if model.shown { renderPicker() }
    }

    func openPicker(click: ClickPoint?) {
        model.openPanel(click: click)
        processActions()
    }

    func windowDidResignKey(_ notification: Notification) {
        if model.shown {
            model.dismissPanel()
            processActions()
        }
    }

    private func dispatch(_ msg: PickerMsg) {
        model.now = ProcessInfo.processInfo.systemUptime
        model.update(msg)
        if let deadline = model.shortcutDeadline {
            shortcutTimer?.invalidate()
            let delay = max(deadline - model.now, 0.01)
            shortcutTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.model.update(.tick(ProcessInfo.processInfo.systemUptime))
                    if self.model.shown { self.renderPicker() }
                }
            }
        } else {
            shortcutTimer?.invalidate()
            shortcutTimer = nil
        }
        processActions()
        if model.shown { renderPicker(after: msg) }
    }

    private func processActions() {
        for action in model.takeActions() {
            switch action {
            case .update(let effect):
                handleUpdate(effect)
            case .savePriorities:
                if priorityFile.allowsAutomaticSave {
                    do {
                        try priorityFile.save(model.priorities)
                    } catch {
                        model.problem = error.localizedDescription
                    }
                }
            case .selectDefault(let dev):
                audioRefresh.invalidate()
                queuedVolume = nil
                audioQueue.async { [weak self, audio] in
                    let err: String?
                    do {
                        try audio.selectDefault(dev)
                        err = nil
                    } catch {
                        err = "\(error)"
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if let err { self.model.problem = err }
                        self.scheduleAudioRefresh()
                    }
                }
            case .setVolume(let dev, let value):
                audioRefresh.invalidate()
                if queuedVolume?.replace(for: dev, value: value) == true { continue }
                let write = VolumeWrite(device: dev, value: value)
                queuedVolume = write
                audioQueue.async { [weak self, audio, display] in
                    guard let value = write.take() else { return }
                    let native = audio.nativeControls(for: dev)
                    do {
                        if native.volume.isAvailable {
                            try audio.setVolume(for: dev, value: value)
                        } else if dev.direction == .output {
                            try display.ddcSetVolume(audioName: dev.name, value: value)
                        }
                    } catch {
                        DispatchQueue.main.async { [weak self] in
                            self?.model.problem = "\(error)"
                            if self?.model.shown == true { self?.renderPicker() }
                        }
                    }
                }
            case .setMuted(let dev, let muted):
                audioRefresh.invalidate()
                queuedVolume = nil
                audioQueue.async { [weak self, audio, display] in
                    let native = audio.nativeControls(for: dev)
                    do {
                        if native.muted.isAvailable {
                            try audio.setMuted(for: dev, muted: muted)
                        } else if dev.direction == .output {
                            try display.ddcSetMuted(audioName: dev.name, muted: muted)
                        }
                    } catch {
                        DispatchQueue.main.async { [weak self] in
                            self?.model.problem = "\(error)"
                            if self?.model.shown == true { self?.renderPicker() }
                        }
                    }
                }
            case .connectBluetooth(let address, let request):
                bluetoothQueue.async { [weak self, bluetooth] in
                    let err: String?
                    do {
                        switch request.action {
                        case .connect: try bluetooth.connect(address: address)
                        case .disconnect: try bluetooth.disconnect(address: address)
                        }
                        err = nil
                    } catch {
                        err = "\(error)"
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if let err {
                            self.model.bluetooth.fail(address: address, request: request, error: err)
                        }
                        self.scheduleAudioRefresh()
                    }
                }
            case .syncTray(let glyph, let tooltip):
                tray.update(glyph: glyph, tooltip: tooltip)
            case .displayEffects(let effects):
                for fx in effects {
                    switch fx {
                    case .start(let session):
                        requestDisplayRefresh(session: session)
                        displayTimer?.invalidate()
                        displayTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                            Task { @MainActor in
                                guard let self, self.model.shown, self.model.priorities.displaysOpen else { return }
                                self.requestDisplayRefresh(session: self.model.displays.session, periodic: true)
                            }
                        }
                    case .stop:
                        displayTimer?.invalidate()
                        displayTimer = nil
                    case .write(.brightness(let disp, let level)):
                        let session = model.displays.session
                        displayQueue.async { [weak self, display] in
                            let err: String?
                            do { try display.setBrightness(for: disp, value: level); err = nil }
                            catch { err = "\(error)" }
                            DispatchQueue.main.async { [weak self] in
                                guard let self else { return }
                                self.model.displays.brightnessWritten(session: session, uuid: disp.uuid, error: err)
                                self.processActions()
                                if self.model.shown { self.renderPicker() }
                            }
                        }
                    case .write(.mode(let id, let uuid, let name, let resolution)):
                        let session = model.displays.session
                        displayQueue.async { [weak self, display] in
                            let res: Result<ModeTarget, String>
                            do { res = .success(try display.setScreenMode(id: id, uuid: uuid, resolution: resolution)) }
                            catch { res = .failure("\(error)") }
                            DispatchQueue.main.async { [weak self] in
                                guard let self else { return }
                                if self.model.displays.resolutionApplied(session: session, uuid: uuid, name: name, result: res) {
                                    self.positionPanel()
                                }
                                if self.model.shown { self.renderPicker() }
                            }
                        }
                    }
                }
            case .setOpenAtLogin(let on):
                do {
                    try system.setLoginItem(enabled: on)
                    model.loginItemError = nil
                    model.loginItemStatus = system.loginItemStatus()
                } catch {
                    model.loginItemError = "\(error)"
                }
            case .openLoginItems:
                system.openLoginItemsSettings()
            case .setMediaKeys(let wanted, let prompt):
                model.keyAccess = mediaKeys.setWanted(wanted, prompt: prompt)
                refreshMediaKeyGate()
            case .allowMediaKeys:
                model.keyAccess = mediaKeys.allowInSystemSettings()
            case .syncAlerts:
                pollActivity()
            case .dismissWindow:
                shortcutTimer?.invalidate()
                shortcutTimer = nil
                panel.orderOut(nil)
            case .showWindow:
                model.appearance = system.appearance()
                model.loginItemStatus = system.loginItemStatus()
                if model.priorities.hardwareKeys {
                    model.keyAccess = mediaKeys.status(wanted: true)
                }
                scheduleAudioRefresh()
                renderPicker()
                positionPanel()
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(pickerView)
            case .repositionWindow:
                positionPanel()
            }
        }
    }

    private func renderPicker(after message: PickerMsg? = nil) {
        pickerView.render(model, after: message)
        let h = min(pickerView.contentHeight, model.maxHeight ?? pickerView.contentHeight)
        var frame = panel.frame
        guard frame.height != h || frame.width != PickerModel.panelWidth else { return }
        let oldTop = frame.maxY
        frame.size = NSSize(width: PickerModel.panelWidth, height: h)
        if oldTop > 0 { frame.origin.y = oldTop - h }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func positionPanel() {
        let h = min(pickerView.contentHeight, model.maxHeight ?? pickerView.contentHeight)
        let screen = screenForTray() ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let maxH = max(visible.height - 16, 160)
        model.maxHeight = maxH
        let finalH = min(h, maxH)
        let x: CGFloat
        if let anchor = tray.anchorFrame {
            x = min(max(anchor.midX - PickerModel.panelWidth * 0.5, visible.minX + 8), visible.maxX - PickerModel.panelWidth - 8)
        } else {
            x = visible.maxX - PickerModel.panelWidth - 14
        }
        let y = visible.maxY - finalH - 6
        panel.setFrame(NSRect(x: x, y: y, width: PickerModel.panelWidth, height: finalH), display: true)
    }

    private func screenForTray() -> NSScreen? {
        if let anchor = tray.anchorFrame {
            let pt = NSPoint(x: anchor.midX, y: anchor.midY)
            if let s = NSScreen.screens.first(where: { $0.frame.contains(pt) }) { return s }
        }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
    }

    private func scheduleAudioRefresh() {
        guard !terminating, audioRefresh.begin() else { return }
        audioQueue.async { [weak self, audio, bluetooth, display] in
            let lid = display.lidIsClosed()
            let paired = bluetooth.pairedDevices()
            let devResult: Result<[Device], String>
            do { devResult = .success(try audio.devices()) }
            catch { devResult = .failure("\(error)") }

            var inCtrl = Controls()
            var outCtrl = Controls()
            if case .success(let devs) = devResult {
                if let inDev = devs.first(where: { $0.direction == .input && $0.active && $0.available }) {
                    inCtrl = audio.nativeControls(for: inDev)
                }
                if let outDev = devs.first(where: { $0.direction == .output && $0.active && $0.available }) {
                    let native = audio.nativeControls(for: outDev)
                    if !native.volume.isAvailable {
                        let ddc = display.ddcControls(audioName: outDev.name)
                        outCtrl = (ddc.volume.isAvailable || ddc.muted.isAvailable) ? ddc : native
                    } else {
                        outCtrl = native
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.audioRefresh.finish() {
                    self.scheduleAudioRefresh()
                    return
                }
                guard !self.terminating else { return }
                switch devResult {
                case .success(let devs):
                    let changed = self.model.applyAudio(devs, paired: paired, lidClosed: lid, input: inCtrl, output: outCtrl)
                    self.processActions()
                    if changed && self.model.shown { self.renderPicker() }
                case .failure(let err):
                    self.model.problem = err
                    if self.model.shown { self.renderPicker() }
                }
                self.refreshMediaKeyGate()
            }
        }
    }

    private func requestDisplayRefresh(session: UInt64, periodic: Bool = false) {
        guard !terminating, model.displays.active, displayRefresh.begin(periodic: periodic) else { return }
        displayQueue.async { [weak self, display] in
            let inventory = display.displayInventory()
            let levels: [(Display, Float)] = inventory.displays.compactMap { d in
                display.brightness(for: d).map { (d, $0) }
            }
            let screens: [(Screen, ModeList)] = inventory.screens.map { s in
                (s, display.screenModes(id: s.id))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.displayRefresh.finish() {
                    self.requestDisplayRefresh(session: self.model.displays.session)
                    return
                }
                if self.model.displays.refreshed(session: session, levels: levels, screens: screens), self.model.shown {
                    self.renderPicker()
                }
            }
        }
    }

    private func pollActivity(periodic: Bool = false) {
        guard !terminating, activityRefresh.begin(periodic: periodic) else { return }
        let flags = model.alertFlags
        activityQueue.async { [weak self, audio] in
            let routes = (try? audio.activeRoutes(input: flags.contains(.micAlert), output: flags.contains(.outputAlert))) ?? []
            let airpods = audio.stepAirPods(enabled: flags.contains(.stereoHFP))
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.activityRefresh.finish() {
                    self.pollActivity()
                    return
                }
                guard !self.terminating, self.model.alertFlags == flags else { return }
                let airpodsChanged = self.model.airpodsStatus?.0 != airpods?.0 || self.model.airpodsStatus?.1 != airpods?.1
                if airpodsChanged {
                    self.model.airpodsStatus = airpods
                    if self.model.shown { self.renderPicker() }
                }
                if let change = activityChange(previous: self.previousRoutes, current: routes) {
                    self.showActivityHUD(change)
                }
                self.previousRoutes = routes
            }
        }
    }

    private func showActivityHUD(_ activity: Activity) {
        hudPopup.activity = activity
        hudPopup.panelOpacity = model.panelOpacity
        hudPopup.sequence += 1
        hudView.render(hudPopup, appearance: model.appearance)
        let h = hudView.contentHeight
        if let screen = screenForTray() ?? NSScreen.main ?? NSScreen.screens.first {
            let v = screen.visibleFrame
            let x: CGFloat
            if let anchor = tray.anchorFrame {
                x = min(max(anchor.midX - PickerModel.activityWidth * 0.5, v.minX + 8), v.maxX - PickerModel.activityWidth - 8)
            } else {
                x = v.maxX - PickerModel.activityWidth - 14
            }
            hudPanel.setFrame(NSRect(x: x, y: v.maxY - h - 6, width: PickerModel.activityWidth, height: h), display: true)
        }
        hudPanel.orderFrontRegardless()
        hudHideTimer?.invalidate()
        hudHideTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hudPanel.orderOut(nil) }
        }
    }

    private func refreshMediaKeyGate() {
        guard model.priorities.hardwareKeys else {
            mediaKeys.updateGate(nil)
            return
        }
        guard !terminating, mediaKeyRefresh.begin() else { return }
        let output = model.controlledDevice(.output)
        let outCtrl = model.outputControls
        displayQueue.async { [weak self, audio, display] in
            var gate = MediaKeyGate()
            if let output, !audio.macosControlsVolume(output), outCtrl.volume.isAvailable {
                gate.volume = output.id
                gate.mute = outCtrl.muted.isAvailable
            }
            let ddcIDs = display.ddcDisplayIDs()
            gate.displays = ddcIDs.map(\.0)
            gate.mainDisplay = CGMainDisplayID()
            DispatchQueue.main.async { [weak self, gate] in
                guard let self else { return }
                if self.mediaKeyRefresh.finish() {
                    self.refreshMediaKeyGate()
                    return
                }
                guard !self.terminating, self.model.priorities.hardwareKeys else { return }
                self.mediaKeys.updateGate(gate)
            }
        }
    }

    private func handleMediaKeyAction(_ action: MediaKeyAction) {
        guard model.priorities.hardwareKeys else { return }
        switch action {
        case .volume(let device, let up, let step):
            guard model.controlledDevice(.output)?.id == device else { return }
            let next = steppedVolume(model.outputControls.volume.value, steps: [(up, step)])
            dispatch(.setVolume(direction: .output, value: next))
        case .toggleMute(let device):
            guard model.controlledDevice(.output)?.id == device else { return }
            dispatch(.toggleMute(.output))
        case .brightness(let displayID, let up, let step):
            displayQueue.async { [weak self, display] in
                guard let match = display.ddcDisplayIDs().first(where: { $0.0 == displayID })?.1,
                      let cur = display.brightness(for: match) else { return }
                let next = nextLevel(cur, up: up, step: step)
                try? display.setBrightness(for: match, value: next)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.model.displays.keyApplied(uuid: match.uuid, level: next), self.model.shown {
                        self.renderPicker()
                    }
                }
            }
        }
    }
}
