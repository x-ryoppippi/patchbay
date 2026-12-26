import Foundation

package enum UpdateChannel: String, CaseIterable, Sendable {
    case stable = "https://github.com/x-ryoppippi/patchbay/releases/latest/download/update.json"
    case nightly = "https://github.com/x-ryoppippi/patchbay/releases/download/nightly/update.json"
}

package struct UpdateFeed: Decodable, Equatable, Sendable {
    package let version: String
    package let build: UInt64
    package let url: URL
    package let sha256: String

    package static func parse(_ data: Data, channel: UpdateChannel) throws -> Self {
        guard data.count <= 16_384, let feed = try? JSONDecoder().decode(Self.self, from: data),
              feed.build > 0, feed.version.utf8.count <= 100,
              feed.sha256.utf8.count == 64, feed.sha256.allSatisfy(\.isHexDigit) else { throw "Invalid update feed" }
        let tag: String
        let version = feed.version
        switch channel {
        case .stable:
            guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else { throw "Invalid stable version" }
            tag = "v" + version
        case .nightly:
            guard let match = version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+-nightly\.([0-9]+)\+[a-f0-9]+/),
                  UInt64(match.1) == feed.build else { throw "Invalid nightly version" }
            tag = "nightly"
        }
        guard feed.url.absoluteString == "https://github.com/x-ryoppippi/patchbay/releases/download/\(tag)/Patchbay-macos-arm64.zip" else {
            throw "Unexpected update location"
        }
        return feed
    }

    package func matches(_ info: [String: Any], channel: UpdateChannel) -> Bool {
        info["CFBundleIdentifier"] as? String == PatchbayConstants.bundleID
            && info["CFBundleExecutable"] as? String == "patchbay"
            && info["CFBundleVersion"] as? String == String(build)
            && info["CFBundleShortVersionString"] as? String == version
            && info["PatchbayUpdateFeed"] as? String == channel.rawValue
    }
}

public enum UpdateStatus: Equatable, Sendable {
    case idle, checking, downloading, current, installing
    case ready(String), deferred(String)
    case download(URL)
    case failed(String)

    public var button: String? {
        switch self {
        case .ready, .deferred: "Restart to Update"
        case .download: "Download"
        case .idle, .failed, .current: "Check for Updates"
        case .checking, .downloading, .installing: nil
        }
    }

    public func label(automatic: Bool) -> String {
        switch self {
        case .idle: automatic ? "Not checked yet" : "Off"
        case .checking: "Checking…"
        case .downloading: "Downloading…"
        case .current: "Up to date"
        case .installing: "Installing…"
        case .ready(let version), .deferred(let version): "Ready to install \(version)"
        case .download: "Update available"
        case .failed(let message): message
        }
    }
}

public struct UpdateState: Equatable, Sendable {
    public let downloadOnly: Bool
    public private(set) var status: UpdateStatus = .idle
    public private(set) var request: UInt64 = 0
    private var automaticRequest = false

    public init(downloadOnly: Bool) {
        self.downloadOnly = downloadOnly
    }

    public var toggleLabel: String {
        downloadOnly ? "Check for updates automatically" : "Install updates automatically"
    }

    mutating func check(automatically: Bool) -> UpdateEffect? {
        switch status {
        case .current, .idle, .failed, .download:
            request &+= 1
            automaticRequest = automatically
            status = .checking
            return .check(request)
        default: return nil
        }
    }

    mutating func disableAutomaticChecks() -> UpdateEffect? {
        guard automaticRequest else { return nil }
        switch status {
        case .checking, .downloading, .ready, .deferred:
            request &+= 1
            status = .idle
            return .discard
        default: return nil
        }
    }

    public func accepts(_ id: UInt64) -> Bool {
        id == request && (status == .checking || status == .downloading)
    }

    mutating func receive(_ result: UpdateStatus, request id: UInt64) {
        guard accepts(id) else { return }
        switch (status, result) {
        case (.checking, .current), (_, .failed):
            status = result
        case (.checking, .download) where downloadOnly:
            status = result
        case (.checking, .downloading) where !downloadOnly,
             (.downloading, .ready) where !downloadOnly:
            status = result
        default: break
        }
    }

    mutating func install(explicit: Bool) -> UpdateEffect? {
        guard !downloadOnly else { return nil }
        switch status {
        case .ready: break
        case .deferred where explicit: break
        default: return nil
        }
        status = .installing
        return .install
    }

    package mutating func terminationCancelled(_ message: String, stagedVersion: String?) {
        if let stagedVersion {
            status = .deferred(stagedVersion)
        } else {
            switch status {
            case .installing, .checking, .downloading: status = .failed(message)
            default: break
            }
        }
    }
}

public enum UpdateEffect: Equatable, Sendable {
    case check(UInt64)
    case open(URL)
    case schedule(Bool)
    case discard
    case install
}

extension PickerModel {
    public mutating func checkForUpdates(automatically: Bool) {
        guard !automatically || priorities.autoUpdate,
              let effect = updates?.check(automatically: automatically) else { return }
        pendingActions.append(.update(effect))
    }

    public mutating func updateProgress(_ status: UpdateStatus, request: UInt64) {
        guard updates?.accepts(request) == true else { return }
        updates?.receive(status, request: request)
        if !shown { installReadyUpdate() }
    }

    mutating func toggleAutomaticUpdates() {
        guard updates != nil else { return }
        priorities.autoUpdate.toggle()
        pendingActions.append(.savePriorities)
        pendingActions.append(.update(.schedule(priorities.autoUpdate)))
        if !priorities.autoUpdate, let effect = updates?.disableAutomaticChecks() {
            pendingActions.append(.update(effect))
        }
    }

    mutating func performUpdateAction() {
        switch updates?.status {
        case .ready, .deferred: installReadyUpdate(explicit: true)
        case .download(let url): pendingActions.append(.update(.open(url)))
        default: checkForUpdates(automatically: false)
        }
    }

    mutating func installReadyUpdate(explicit: Bool = false) {
        if let effect = updates?.install(explicit: explicit) { pendingActions.append(.update(effect)) }
    }
}
