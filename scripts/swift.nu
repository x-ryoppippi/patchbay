#!/usr/bin/env nix
#! nix shell --inputs-from .. nixpkgs#nushell --command nu --no-config-file

export def --wrapped run-swift [...args: string] {
    let testing = $args.0? == test or ($args.0? == build and '--build-tests' in $args)
    let custom = $args | any {|argument| $argument =~ '^--(scratch|package)-path(=|$)' }
    let invocation = if $testing and not $custom {
        [
            $args.0
            --scratch-path
            .build/tests
            ...($args | skip 1)
        ]
    } else { $args }
    let xcode = "/Applications/Xcode.app/Contents/Developer"
    let sdk = $"($xcode)/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    if ($sdk | path exists) {
        with-env {
            DEVELOPER_DIR: $xcode
            SDKROOT: $sdk
        } {
            ^/usr/bin/swift ...$invocation
        }
    } else {
        ^/usr/bin/swift ...$invocation
    }
}

def --wrapped main [...args: string] {
    run-swift ...$args
}
