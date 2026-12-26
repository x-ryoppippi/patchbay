import CryptoKit
import Foundation
import LightweightCodeRequirements
import Testing
@testable import PatchbayCore
@testable import PatchbayHardware

@Suite("Update staging and installation")
struct AppUpdaterTests {
    private let files = FileManager.default

    private struct Fixture {
        let target: URL
        let archive: Data
        let metadata: Data
        let updater: AppUpdater
        let feed: UpdateFeed
    }

    private func fixture(
        build: UInt64 = 41, channel: UpdateChannel = .stable, translocated: Bool = false,
        signedChannel: UpdateChannel? = nil, signedBuild: String = "42", signedID: String = PatchbayConstants.bundleID,
        test: (Fixture) throws -> Void
    ) throws {
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let target = root.appendingPathComponent(translocated ? "AppTranslocation/Patchbay.app" : "Installed/Patchbay.app")
        let bundle = root.appendingPathComponent("Patchbay.app")
        try files.createDirectory(at: target.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: target.appendingPathComponent("Contents/MacOS/patchbay"))
        try Data("old".utf8).write(to: target.appendingPathComponent("Contents/Info.plist"))
        try Data("old".utf8).write(to: target.appendingPathComponent("marker"))
        for directory in [target, bundle] {
            let helpers = directory.appendingPathComponent("Contents/Helpers")
            try files.createDirectory(at: helpers, withIntermediateDirectories: true)
            try Data("helper".utf8).write(to: helpers.appendingPathComponent("m1ddc"))
        }
        try files.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: bundle.appendingPathComponent("Contents/MacOS/patchbay"))
        let version = channel == .stable ? "1.1.3" : "1.1.3-nightly.42+abc1234"
        let tag = channel == .stable ? "v" + version : "nightly"
        let info = [
            "CFBundleIdentifier": signedID,
            "CFBundleExecutable": "patchbay",
            "CFBundleVersion": signedBuild,
            "CFBundleShortVersionString": version,
            "PatchbayUpdateFeed": (signedChannel ?? channel).rawValue
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let zip = root.appendingPathComponent("update.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", bundle.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        try #require(ditto.terminationStatus == 0)
        let archive = try Data(contentsOf: zip)
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let metadata = Data("""
        {"version":"\(version)","build":42,"url":"https://github.com/x-ryoppippi/patchbay/releases/download/\(tag)/Patchbay-macos-arm64.zip","sha256":"\(digest)"}
        """.utf8)
        let updater = try #require(AppUpdater(bundle: target, channel: channel, build: build) { url in
            let binary = try Data(contentsOf: url.appendingPathComponent("Contents/MacOS/patchbay"))
            guard binary == Data("new".utf8) else { throw "Rejected test signature" }
            return try LaunchCodeRequirement.allOf { SigningIdentifier(PatchbayConstants.bundleID) }
        })
        let feed = try UpdateFeed.parse(metadata, channel: channel)
        try test(Fixture(target: target, archive: archive, metadata: metadata, updater: updater, feed: feed))
        let remaining = try files.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        #expect(remaining == ["Patchbay.app"])
    }

    @Test func swapAndRollback() throws {
        try fixture { f in
            let feed = try #require(try f.updater.check(data: f.metadata))
            let staged = try f.updater.stage(feed, archive: f.archive)
            try staged.install(relaunch: false)
            #expect(throws: (any Error).self) { try staged.install(relaunch: false) }
            #expect(try Data(contentsOf: f.target.appendingPathComponent("Contents/MacOS/patchbay")) == Data("new".utf8))
            #expect(!files.fileExists(atPath: f.target.appendingPathComponent("marker").path))
        }
        try fixture { f in
            let staged = try f.updater.stage(f.feed, archive: f.archive)
            #expect(throws: (any Error).self) {
                try staged.install { _, _ in throw "Launch failed" }
            }
            #expect(try Data(contentsOf: f.target.appendingPathComponent("marker")) == Data("old".utf8))
        }
        try fixture { f in
            let staged = try f.updater.stage(f.feed, archive: f.archive)
            #expect(throws: (any Error).self) {
                try staged.install { url, _ in
                    try files.removeItem(at: url)
                    throw "Launch target disappeared"
                }
            }
            #expect(try Data(contentsOf: f.target.appendingPathComponent("marker")) == Data("old".utf8))
        }
    }

    @Test(arguments: UpdateChannel.allCases)
    func verifyPackagedReleaseAgainstItsOwnFeed(channel: UpdateChannel) throws {
        try fixture(channel: channel) { f in
            #expect(try f.updater.check(data: f.metadata) == f.feed)
            #expect(throws: (any Error).self) { try f.updater.verifyRelease(metadata: f.metadata) }
            try f.updater.stage(f.feed, archive: f.archive).install(relaunch: false)
            let installed = try #require(AppUpdater(bundle: f.target, channel: channel, build: 42) { _ in
                try LaunchCodeRequirement.allOf { SigningIdentifier(PatchbayConstants.bundleID) }
            })
            try installed.verifyRelease(metadata: f.metadata)
            let wrongVersion = String(decoding: f.metadata, as: UTF8.self).replacingOccurrences(of: "1.1.3", with: "1.1.4")
            #expect(throws: (any Error).self) { try installed.verifyRelease(metadata: Data(wrongVersion.utf8)) }
            #expect(try installed.check(data: f.metadata) == nil)
        }
    }

    @Test func rollbackPreservesOtherInstallsAndTheOriginalBundle() throws {
        try fixture { f in
            let binary = f.target.appendingPathComponent("Contents/MacOS/patchbay")
            do {
                let staged = try f.updater.stage(f.feed, archive: f.archive)
                #expect(throws: (any Error).self) {
                    try staged.install { _, _ in
                        try Data("newer".utf8).write(to: binary, options: .atomic)
                        throw "App replaced during launch"
                    }
                }
            }
            #expect(try Data(contentsOf: binary) == Data("newer".utf8))
            let parent = f.target.deletingLastPathComponent()
            let recovery = try #require(try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(".Patchbay-update-") })
            #expect(try Data(contentsOf: recovery.appendingPathComponent("Patchbay.app/marker")) == Data("old".utf8))
            try files.removeItem(at: recovery)
        }
    }

    @Test func rollbackKeepsAnInstallationDisplacedByTheSwap() throws {
        try fixture { f in
            let binary = f.target.appendingPathComponent("Contents/MacOS/patchbay")
            do {
                let staged = try f.updater.stage(f.feed, archive: f.archive)
                var rollingBack = false
                #expect(throws: (any Error).self) {
                    try staged.install(rename: { candidate, target, flags in
                        if rollingBack {
                            do { try Data("concurrent".utf8).write(to: binary, options: .atomic) }
                            catch { return -1 }
                        }
                        return renamex_np(candidate, target, flags)
                    }) { _, _ in
                        rollingBack = true
                        throw "Launch failed"
                    }
                }
            }
            #expect(try Data(contentsOf: binary) == Data("old".utf8))
            let parent = f.target.deletingLastPathComponent()
            let recovery = try #require(try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(".Patchbay-update-") })
            let displaced = recovery.appendingPathComponent("Patchbay.app/Contents/MacOS/patchbay")
            #expect(try Data(contentsOf: displaced) == Data("concurrent".utf8))
            try files.removeItem(at: recovery)
        }
    }

    @Test func rejectChangedTargetOrCandidateAtInstallTime() throws {
        try fixture { f in
            let staged = try f.updater.stage(f.feed, archive: f.archive)
            let parent = f.target.deletingLastPathComponent()
            let folder = try #require(try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(".Patchbay-update-") })
            try Data("changed".utf8).write(to: folder.appendingPathComponent("Patchbay.app/Contents/MacOS/patchbay"))
            #expect(throws: (any Error).self) { try staged.install(relaunch: false) }
            #expect(files.fileExists(atPath: f.target.appendingPathComponent("marker").path))
        }
        try fixture { f in
            let staged = try f.updater.stage(f.feed, archive: f.archive)
            let binary = f.target.appendingPathComponent("Contents/MacOS/patchbay")
            try Data("more recent".utf8).write(to: binary, options: .atomic)
            #expect(throws: (any Error).self) { try staged.install(relaunch: false) }
            #expect(try Data(contentsOf: binary) == Data("more recent".utf8))
        }
    }

    @Test func rejectsChangesToEitherHelper() throws {
        try fixture { f in
            let staged = try f.updater.stage(f.feed, archive: f.archive)
            let helper = f.target.appendingPathComponent("Contents/Helpers/m1ddc")
            try Data("replacement".utf8).write(to: helper, options: .atomic)
            #expect(throws: (any Error).self) { try staged.install(relaunch: false) }
            #expect(try Data(contentsOf: helper) == Data("replacement".utf8))
        }
        try fixture { f in
            let updater = try #require(AppUpdater(bundle: f.target, channel: .stable, build: 41) { candidate in
                let helper = candidate.appendingPathComponent("Contents/Helpers/m1ddc")
                try Data("changed after checking the signature".utf8).write(to: helper, options: .atomic)
                return try LaunchCodeRequirement.allOf { SigningIdentifier(PatchbayConstants.bundleID) }
            })
            #expect(throws: (any Error).self) { try updater.stage(f.feed, archive: f.archive) }
            #expect(files.fileExists(atPath: f.target.appendingPathComponent("marker").path))
        }
    }

    @Test func rejectCorruptCrossChannelAndOlderBuilds() throws {
        try fixture { f in
            #expect(throws: (any Error).self) { try f.updater.stage(f.feed, archive: Data()) }
        }
        for build: UInt64 in [42, 43] {
            try fixture(build: build) { f in
                let update = try f.updater.check(data: f.metadata)
                #expect(update == nil)
                #expect(throws: (any Error).self) { try f.updater.stage(f.feed, archive: f.archive) }
            }
        }
        try fixture(translocated: true) { f in
            #expect(f.updater.downloadOnly)
            #expect(throws: (any Error).self) { try f.updater.stage(f.feed, archive: f.archive) }
        }
        for channel in UpdateChannel.allCases {
            let other: UpdateChannel = channel == .stable ? .nightly : .stable
            try fixture(channel: channel, signedChannel: other) { f in
                #expect(throws: (any Error).self) { try UpdateFeed.parse(f.metadata, channel: other) }
                #expect(throws: (any Error).self) { try f.updater.stage(f.feed, archive: f.archive) }
            }
        }
        for (build, id) in [("41", PatchbayConstants.bundleID), ("42", "another.app")] {
            try fixture(signedBuild: build, signedID: id) { f in
                #expect(throws: (any Error).self) { try f.updater.stage(f.feed, archive: f.archive) }
            }
        }
    }
}
