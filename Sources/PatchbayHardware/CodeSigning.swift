import Darwin
import Foundation
import LightweightCodeRequirements
import PatchbayCore
import Security

enum CodeSigning {
    enum Identity: Equatable, Sendable {
        case adHoc
        case developerID(String)
    }

    static let current: Identity? = {
        var code: SecCode?
        var disk: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
              let properties = signingInfo(disk) else { return nil }
        if let team = properties[kSecCodeInfoTeamIdentifier as String] as? String {
            guard let requirement = developerID(team: team, identifier: PatchbayConstants.bundleID),
                  SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
            return .developerID(team)
        }
        return isAdHoc(properties) ? .adHoc : nil
    }()

    private static func signingInfo(_ code: SecStaticCode) -> [String: Any]? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return info as? [String: Any]
    }

    private static func isAdHoc(_ properties: [String: Any]) -> Bool {
        guard let flags = properties[kSecCodeInfoFlags as String] as? UInt32 else { return false }
        return SecCodeSignatureFlags(rawValue: flags).contains(.adhoc)
    }

    private static func developerID(team: String, identifier: String) -> SecRequirement? {
        guard !team.isEmpty, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
        let text = """
        identifier "\(identifier)" and anchor apple generic
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        and certificate leaf[subject.OU] = "\(team)"
        """
        return requirement(text)
    }

    private static func requirement(_ text: String) -> SecRequirement? {
        var result: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &result) == errSecSuccess else { return nil }
        return result
    }

    static func verify(_ url: URL, signedBy identity: Identity, helper: Bool) -> LaunchCodeRequirement? {
        let identifier = PatchbayConstants.bundleID + (helper ? ".m1ddc" : "")
        let expected: SecRequirement?
        switch identity {
        case .adHoc:
            guard helper else { return nil }
            expected = requirement("identifier \"\(identifier)\"")
        case .developerID(let team):
            expected = developerID(team: team, identifier: identifier)
        }
        var code: SecStaticCode?
        guard let expected, SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, expected) == errSecSuccess,
              let info = signingInfo(code), isAdHoc(info) == (identity == .adHoc),
              let hash = info[kSecCodeInfoUnique as String] as? Data else { return nil }
        switch identity {
        case .adHoc:
            return try? LaunchCodeRequirement.allOf { CodeDirectoryHash(hash) }
        case .developerID(let team):
            return try? LaunchCodeRequirement.allOf {
                CodeDirectoryHash(hash)
                TeamIdentifier(team)
                ValidationCategory(.developerID)
            }
        }
    }
}

struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let seconds: Int
    let nanoseconds: Int

    init?(_ url: URL, directory: Bool = false) {
        var details = stat()
        guard url.resolvingSymlinksInPath().path == url.path,
              lstat(url.path, &details) == 0,
              details.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { return nil }
        device = details.st_dev
        inode = details.st_ino
        seconds = details.st_ctimespec.tv_sec
        nanoseconds = details.st_ctimespec.tv_nsec
    }
}

struct VerifiedHelper: Sendable {
    static let bundled: Self? = {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let count = proc_pidpath(getpid(), &path, UInt32(path.count))
        guard count > 0, let identity = CodeSigning.current else { return nil }
        let executable = URL(fileURLWithFileSystemRepresentation: path, isDirectory: false, relativeTo: nil)
        return Self(executable: executable) { CodeSigning.verify($0, signedBy: identity, helper: true) }
    }()

    private let path: URL
    private let identity: FileIdentity
    private let requirement: LaunchCodeRequirement

    init?(executable: URL, verify: (URL) -> LaunchCodeRequirement?) {
        let macOS = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents" else { return nil }
        let helper = contents.appendingPathComponent("Helpers/m1ddc")
        guard let original = FileIdentity(helper), FileManager.default.isExecutableFile(atPath: helper.path),
              let requirement = verify(helper), FileIdentity(helper) == original else { return nil }
        path = helper
        identity = original
        self.requirement = requirement
    }

    func makeProcess() -> Process? {
        guard FileIdentity(path) == identity else { return nil }
        let process = Process()
        process.executableURL = path
        process.launchRequirement = requirement
        return process
    }
}
