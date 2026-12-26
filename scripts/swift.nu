#!/usr/bin/env nu

def main [...args: string] {
    let xcode = "/Applications/Xcode.app/Contents/Developer"
    let sdk = $"($xcode)/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    if ($sdk | path exists) {
        with-env {
            DEVELOPER_DIR: $xcode
            SDKROOT: $sdk
        } {
            ^/usr/bin/swift ...$args
        }
    } else {
        ^/usr/bin/swift ...$args
    }
}
