import Foundation
import LightweightCodeRequirements
import Testing
@testable import PatchbayHardware

@Suite("Bundled helper verification")
struct CodeSigningTests {
    private let files = FileManager.default

    private func fixture(_ test: (URL, URL) throws -> Void) throws {
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let executable = root.appendingPathComponent("Patchbay.app/Contents/MacOS/patchbay")
        let helper = root.appendingPathComponent("Patchbay.app/Contents/Helpers/m1ddc")
        defer { try? files.removeItem(at: root) }
        for path in [executable, helper] {
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: path)
        }
        try test(executable, helper)
    }

    @Test func rejectsSubstitutionBeforeAndAfterVerification() throws {
        let requirement = try LaunchCodeRequirement.allOf { SigningIdentifier("com.ryoppippi.patchbay.m1ddc") }
        try fixture { executable, helper in
            #expect(VerifiedHelper(executable: executable) { _ in nil } == nil)
            let alias = helper.deletingLastPathComponent().appendingPathComponent("alias")
            try files.createSymbolicLink(at: alias, withDestinationURL: executable)
            let verified = try #require(VerifiedHelper(executable: alias) { $0 == helper ? requirement : nil })
            let process = try #require(verified.makeProcess())
            #expect(process.executableURL == helper)
            #expect(process.launchRequirement == requirement)
            try files.removeItem(at: helper)
            try files.copyItem(at: executable, to: helper)
            #expect(verified.makeProcess() == nil)
            #expect(VerifiedHelper(executable: executable) { url in
                try? files.removeItem(at: url)
                return requirement
            } == nil)
        }
    }

    @Test func rejectsLinksAndNonExecutables() throws {
        let requirement = try LaunchCodeRequirement.allOf { SigningIdentifier("com.ryoppippi.patchbay.m1ddc") }
        try fixture { executable, helper in
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: helper.path)
            #expect(VerifiedHelper(executable: executable) { _ in requirement } == nil)
            try files.removeItem(at: helper)
            try files.createSymbolicLink(at: helper, withDestinationURL: executable)
            #expect(VerifiedHelper(executable: executable) { _ in requirement } == nil)
            try files.removeItem(at: helper)
            try files.createDirectory(at: helper, withIntermediateDirectories: false)
            #expect(VerifiedHelper(executable: executable) { _ in requirement } == nil)
            let directory = helper.deletingLastPathComponent()
            let alternate = directory.deletingLastPathComponent().appendingPathComponent("alternate")
            try files.removeItem(at: directory)
            try files.createDirectory(at: alternate, withIntermediateDirectories: false)
            try files.copyItem(at: executable, to: alternate.appendingPathComponent("m1ddc"))
            try files.createSymbolicLink(at: directory, withDestinationURL: alternate)
            #expect(VerifiedHelper(executable: executable) { _ in requirement } == nil)
        }
    }

    @Test func localSignatureIsInvalidForUpdatesAndReleaseHelpers() throws {
        try fixture { _, helper in
            #expect(CodeSigning.verify(helper, signedBy: .adHoc, helper: true) == nil)
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", "--identifier", "com.ryoppippi.patchbay.m1ddc", helper.path]
            try sign.run()
            sign.waitUntilExit()
            try #require(sign.terminationStatus == 0)
            #expect(CodeSigning.verify(helper, signedBy: .adHoc, helper: true) != nil)
            #expect(CodeSigning.verify(helper, signedBy: .adHoc, helper: false) == nil)
            #expect(CodeSigning.verify(helper, signedBy: .developerID("ABCD123456"), helper: true) == nil)
            #expect(CodeSigning.verify(helper, signedBy: .developerID(""), helper: true) == nil)
        }
    }
}
