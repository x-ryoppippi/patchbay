import CryptoKit
import Darwin
import Foundation
import LightweightCodeRequirements
import PatchbayCore
import Synchronization

private struct BundleIdentity: Equatable, Sendable {
    let directory: FileIdentity
    let executable: FileIdentity
    let helper: FileIdentity
    let metadata: FileIdentity

    init?(_ url: URL) {
        guard let directory = FileIdentity(url, directory: true),
              let executable = FileIdentity(url.appendingPathComponent("Contents/MacOS/patchbay")),
              let helper = FileIdentity(url.appendingPathComponent("Contents/Helpers/m1ddc")),
              let metadata = FileIdentity(url.appendingPathComponent("Contents/Info.plist")) else { return nil }
        self.directory = directory
        self.executable = executable
        self.helper = helper
        self.metadata = metadata
    }

    func moved(to url: URL) -> Bool {
        guard let other = Self(url) else { return false }
        return directory.device == other.directory.device && directory.inode == other.directory.inode
            && executable == other.executable && helper == other.helper && metadata == other.metadata
    }
}

package struct AppUpdater: Sendable {
    private let bundle: URL
    private let installed: BundleIdentity
    private let channel: UpdateChannel
    private let build: UInt64
    private let verify: @Sendable (URL) throws -> LaunchCodeRequirement
    package let downloadOnly: Bool

    package static func current() -> Self? {
        let app = Bundle.main
        guard ProcessInfo.processInfo.environment["PATCHBAY_DISABLE_UPDATES"] != "1",
              let feed = app.object(forInfoDictionaryKey: "PatchbayUpdateFeed") as? String,
              let channel = UpdateChannel(rawValue: feed),
              let version = app.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = UInt64(version), case .developerID(let team) = CodeSigning.current else { return nil }
        return Self(bundle: app.bundleURL.resolvingSymlinksInPath(), channel: channel, build: build) { url in
            guard let requirement = CodeSigning.verify(url, signedBy: .developerID(team), helper: false),
                  VerifiedHelper(executable: url.appendingPathComponent("Contents/MacOS/patchbay"), verify: {
                      CodeSigning.verify($0, signedBy: .developerID(team), helper: true)
                  }) != nil else { throw "Update signature rejected" }
            try run("/usr/sbin/spctl", ["--assess", "--type", "execute", url.path], failure: "Gatekeeper rejected the update")
            return requirement
        }
    }

    init?(bundle: URL, channel: UpdateChannel, build: UInt64, verify: @escaping @Sendable (URL) throws -> LaunchCodeRequirement) {
        guard let installed = BundleIdentity(bundle) else { return nil }
        self.bundle = bundle
        self.installed = installed
        self.channel = channel
        self.build = build
        self.verify = verify
        downloadOnly = bundle.pathComponents.contains("AppTranslocation")
            || !FileManager.default.isWritableFile(atPath: bundle.path)
            || !FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
    }

    package func check() async throws -> UpdateFeed? {
        guard let url = URL(string: channel.rawValue) else { throw "Invalid update channel" }
        return try check(data: await Self.download(url, limit: 16_384, timeout: 60))
    }

    func check(data: Data) throws -> UpdateFeed? {
        let feed = try UpdateFeed.parse(data, channel: channel)
        return feed.build > build ? feed : nil
    }

    package func verifyRelease(metadata: Data) throws {
        let feed = try UpdateFeed.parse(metadata, channel: channel)
        guard feed.build == build else { throw "Release build number mismatch" }
        _ = try validate(bundle, feed: feed)
    }

    package func stage(_ feed: UpdateFeed) async throws -> StagedUpdate {
        guard !downloadOnly else { throw "Download only" }
        let data = try await Self.download(feed.url, limit: 64 * 1024 * 1024, timeout: 900)
        try Task.checkCancellation()
        return try stage(feed, archive: data)
    }

    func stage(_ feed: UpdateFeed, archive: Data) throws -> StagedUpdate {
        guard !downloadOnly, feed.build > build else { throw "Cannot install this build" }
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard digest == feed.sha256.lowercased() else { throw "Update checksum mismatch" }
        let folder = bundle.deletingLastPathComponent().appendingPathComponent(".Patchbay-update-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let zip = folder.appendingPathComponent("update.zip")
            try archive.write(to: zip, options: .withoutOverwriting)
            try Self.run("/usr/bin/tar", ["-xf", zip.path, "-C", folder.path, "Patchbay.app"], failure: "Cannot unpack update")
            try FileManager.default.removeItem(at: zip)
            let update = StagedUpdate(folder: folder, updater: self, feed: feed)
            _ = try validate(update.candidate, feed: feed)
            return update
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func validate(_ url: URL, feed: UpdateFeed) throws -> (BundleIdentity, LaunchCodeRequirement) {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let identity = BundleIdentity(url) else { throw "Invalid update bundle" }
        let requirement = try verify(url)
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil)
        guard let metadata = info as? [String: Any], feed.matches(metadata, channel: channel) else {
            throw "Update channel or version mismatch"
        }
        guard BundleIdentity(url) == identity else { throw "Update changed during verification" }
        return (identity, requirement)
    }

    private static func download(_ url: URL, limit: Int, timeout: TimeInterval) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url, delegate: SecureRedirects())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", response.expectedContentLength <= limit else { throw "Download failed" }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw "Download too large" }
            data.append(byte)
        }
        return data
    }

    private final class SecureRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let host = request.url?.host ?? ""
            let allowed = host == "github.com" || host.hasSuffix(".githubusercontent.com")
            completionHandler(allowed && request.url?.scheme == "https" ? request : nil)
        }
    }

    private static func run(_ tool: String, _ arguments: [String], failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw failure }
    }

    package final class StagedUpdate: Sendable {
        private enum State { case pending, claimed, preserveBackup }
        private let state = Mutex(State.pending)
        private let folder: URL
        private let updater: AppUpdater
        private let feed: UpdateFeed
        package var version: String { feed.version }
        fileprivate var candidate: URL { folder.appendingPathComponent("Patchbay.app") }

        fileprivate init(folder: URL, updater: AppUpdater, feed: UpdateFeed) {
            self.folder = folder
            self.updater = updater
            self.feed = feed
        }

        deinit {
            guard state.withLock({ $0 != .preserveBackup }) else { return }
            try? FileManager.default.removeItem(at: folder)
        }

        package func install(relaunch: Bool) throws {
            try install { url, requirement in
                guard relaunch else { return }
                let process = Process()
                process.executableURL = url.appendingPathComponent("Contents/MacOS/patchbay")
                process.launchRequirement = requirement
                process.arguments = ["--relaunch-after", String(getpid())]
                try process.run()
            }
        }

        func install(
            rename: (String, String, UInt32) -> Int32 = { renamex_np($0, $1, $2) },
            launch: (URL, LaunchCodeRequirement) throws -> Void
        ) throws {
            try state.withLock { state in
                guard state == .pending else { throw "Update already used" }
                state = .claimed
            }
            let target = updater.bundle
            let (replacement, requirement) = try updater.validate(candidate, feed: feed)
            guard feed.build > updater.build, BundleIdentity(target) == updater.installed else { throw "Installed app changed" }
            guard rename(candidate.path, target.path, UInt32(RENAME_SWAP)) == 0 else { throw "Cannot replace Patchbay" }
            do {
                guard replacement.moved(to: target), updater.installed.moved(to: candidate) else { throw "App changed during installation" }
                try launch(target, requirement)
            } catch {
                let flags = replacement.moved(to: target) ? RENAME_SWAP : RENAME_EXCL
                guard updater.installed.moved(to: candidate),
                      rename(candidate.path, target.path, UInt32(flags)) == 0,
                      updater.installed.moved(to: target),
                      flags != RENAME_SWAP || replacement.moved(to: candidate) else {
                    state.withLock { $0 = .preserveBackup }
                    throw "Restart Patchbay manually"
                }
                throw error
            }
        }
    }

    package static func waitForExit(of parent: pid_t) {
        guard parent > 1, getppid() == parent else { return }
        let exited = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
        source.setEventHandler { exited.signal() }
        source.activate()
        if getppid() == parent { _ = exited.wait(timeout: .now() + 15) }
        source.cancel()
    }
}
