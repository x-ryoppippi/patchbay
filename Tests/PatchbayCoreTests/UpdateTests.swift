import Foundation
import Testing
@testable import PatchbayCore

@Suite("Update policy")
struct UpdateTests {
    private func feed(tag: String = "v1.1.3", version: String = "1.1.3", hash: String = String(repeating: "a", count: 64)) -> Data {
        Data("""
        {"version":"\(version)","build":42,"url":"https://github.com/x-ryoppippi/patchbay/releases/download/\(tag)/Patchbay-macos-arm64.zip","sha256":"\(hash)"}
        """.utf8)
    }

    @Test func acceptOnlyTheExpectedChannelAndAsset() throws {
        let nightly = feed(tag: "nightly", version: "1.1.3-nightly.42+abc123")
        #expect(try UpdateFeed.parse(feed(), channel: .stable).build == 42)
        #expect(try UpdateFeed.parse(nightly, channel: .nightly).build == 42)
        #expect(throws: (any Error).self) { try UpdateFeed.parse(feed(), channel: .nightly) }
        #expect(throws: (any Error).self) { try UpdateFeed.parse(nightly, channel: .stable) }
        for bad in [feed(tag: "v1.2.0"), feed(hash: "01"), feed(hash: String(repeating: "g", count: 64)),
                    feed(version: "../bad"), Data(repeating: 0, count: 16_385)] {
            #expect(throws: (any Error).self) { try UpdateFeed.parse(bad, channel: .stable) }
        }
        #expect(throws: (any Error).self) {
            try UpdateFeed.parse(feed(tag: "nightly", version: "1.1.3-nightly.41+abc123"), channel: .nightly)
        }
    }

    @Test func disabledOrUnsignedCopiesCannotStartAutomaticChecks() {
        var model = PickerModel()
        model.update(.setting(.updateAction))
        model.checkForUpdates(automatically: true)
        #expect(model.takeActions().isEmpty)
        model.updates = UpdateState(downloadOnly: false)
        model.update(.setting(.automaticUpdates))
        #expect(model.takeActions() == [.savePriorities, .update(.schedule(false))])
        model.checkForUpdates(automatically: true)
        #expect(model.takeActions().isEmpty)
        model.update(.setting(.updateAction))
        model.update(.setting(.updateAction))
        #expect(model.takeActions() == [.update(.check(1))])
        model.updateProgress(.current, request: 1)
        #expect(model.updates?.status == .current)
    }

    @Test(arguments: [false, true], [false, true])
    func installsOnceAfterDownload(panelOpen: Bool, explicitRestart: Bool) {
        var model = PickerModel.previewSettings()
        model.shown = panelOpen
        model.checkForUpdates(automatically: true)
        #expect(model.takeActions() == [.update(.check(1))])
        model.updateProgress(.ready("1.1.3"), request: 1)
        #expect(model.updates?.status == .checking)
        model.updateProgress(.downloading, request: 1)
        model.updateProgress(.ready("1.1.3"), request: 1)
        if panelOpen {
            #expect(model.takeActions().isEmpty)
            #expect(model.updates?.status.button == "Restart to Update")
            if explicitRestart {
                model.update(.setting(.updateAction))
            } else {
                model.dismissPanel()
            }
        }
        model.updateProgress(.ready("1.1.3"), request: 1)
        model.dismissPanel()
        #expect(model.takeActions().filter { $0 == .update(.install) }.count == 1)
    }

    @Test(arguments: [false, true])
    func cancellingQuitBeforeInstallationKeepsTheDownload(explicitRestart: Bool) {
        var model = PickerModel.previewSettings()
        model.checkForUpdates(automatically: true)
        model.updateProgress(.downloading, request: 1)
        model.updateProgress(.ready("1.1.3"), request: 1)
        if explicitRestart { model.update(.setting(.updateAction)) }
        let expected: [PickerAction] = explicitRestart ? [.update(.check(1)), .update(.install)] : [.update(.check(1))]
        #expect(model.takeActions() == expected)

        model.updates?.terminationCancelled("Audio unavailable", stagedVersion: "1.1.3")
        #expect(model.updates?.status.button == "Restart to Update")
        model.dismissPanel()
        #expect(!model.takeActions().contains(.update(.install)))
        model.checkForUpdates(automatically: true)
        model.update(.setting(.updateAction))
        #expect(model.takeActions() == [.update(.install)])
        #expect(model.updates?.request == 1)

        model.updates?.terminationCancelled("Swap failed", stagedVersion: nil)
        #expect(model.updates?.status == .failed("Swap failed"))
        model.update(.setting(.updateAction))
        #expect(model.takeActions() == [.update(.check(2))])
    }

    @Test func cancelledRequestsCannotStageOrInstall() {
        var model = PickerModel.previewSettings()
        model.checkForUpdates(automatically: true)
        model.updateProgress(.downloading, request: 1)
        model.update(.setting(.automaticUpdates))
        #expect(model.takeActions().contains(.update(.discard)))
        model.update(.setting(.updateAction))
        let current = model.updates?.request ?? 0
        #expect(current > 1)
        model.updateProgress(.ready("1.1.3"), request: 1)
        model.updateProgress(.failed("Old failure"), request: 1)
        model.dismissPanel()
        #expect(model.updates?.status == .checking)
        #expect(!model.takeActions().contains(.update(.install)))
        model.updateProgress(.failed("Offline"), request: current)
        #expect(model.updates?.status.button == "Check for Updates")
    }

    @Test func readOnlyCopyOpensDownloadWithoutInstalling() throws {
        var model = PickerModel.previewSettings()
        model.updates = UpdateState(downloadOnly: true)
        model.update(.setting(.updateAction))
        let url = try UpdateFeed.parse(feed(), channel: .stable).url
        model.updateProgress(.downloading, request: 1)
        model.updateProgress(.ready("1.1.3"), request: 1)
        #expect(model.updates?.status == .checking)
        model.updateProgress(.download(url), request: 1)
        model.update(.setting(.updateAction))
        model.dismissPanel()
        let actions = model.takeActions()
        #expect(actions.contains(.update(.open(url))))
        #expect(!actions.contains(.update(.install)))
    }
}
