#!/usr/bin/env nix
#! nix shell --inputs-from .. nixpkgs#nushell --command nu --no-config-file

use ./bundle.nu plist-value
use ./e2e-recording.nu record
use ./e2e-state.nu [check-bundle check-evidence]

def main [] { help main }

def 'main run' [app: path, --out: path = 'target/e2e', --record] {
    let app = $app | path expand
    check-bundle (plist-value $app CFBundleIdentifier) (plist-value $app CFBundleExecutable) (plist-value $app PatchbayFixtureVersion)
    let version = plist-value $app CFBundleShortVersionString
    let executable = $app | path join Contents MacOS patchbay
    mkdir $out
    let out = $out | path expand
    let captures = mktemp --directory --tmpdir-path $out 'picker-XXXXXXXX'
    let run = {
        let options = if $record { [--visible] } else { [] }
        let result = ^$executable --e2e-window $captures ...$options | complete
        [$result.stdout $result.stderr] | str join | save --force ($out | path join patchbay.log)
        print $result.stdout
        if $result.exit_code != 0 {
            error make {
                msg: $"Native picker failed with exit code ($result.exit_code) ($result.stderr)"
            }
        }
        check-evidence $captures $version $result.stdout
    }
    let failure = try {
        if $record { record $out $run } else { do $run }
        null
    } catch {|error| $error }
    for image in (glob ($captures | path join '*.png')) {
        mv --force $image ($out | path join ($image | path basename))
    }
    rm --recursive $captures
    if $failure != null { error make $failure }
    print 'Native picker and Settings scenarios passed'
}
