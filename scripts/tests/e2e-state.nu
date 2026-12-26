#!/usr/bin/env nix
#! nix shell --inputs-from ../.. nixpkgs#nushell --command nu --no-config-file

use std/assert
use ../e2e-state.nu [CAPTURES check-bundle check-evidence]

let identifier = 'com.ryoppippi.patchbay'
check-bundle $identifier patchbay '1'
assert error { check-bundle 'other.app' patchbay '1' }
assert error { check-bundle $identifier other '1' }
assert error { check-bundle $identifier patchbay '0' }
let directory = mktemp --directory
assert error { check-evidence $directory 1.1.2 'Version 1.1.2' }
let image = open --raw docs/images/activity-dark.png
for name in $CAPTURES {
    $image | save ($directory | path join $'($name).png')
}
check-evidence $directory 1.1.2 'Version 1.1.2'
check-evidence $directory '1.1.2-nightly.123+abc123' 'Nightly abc123'
assert error { check-evidence $directory 1.1.2 'Version 1.1.20' }
assert error { check-evidence $directory '1.1.2-nightly.123+abcdef' 'Nightly abc123' }
$image | bytes at 0..-2 | save --force ($directory | path join settings-version.png)
assert error { check-evidence $directory 1.1.2 'Version 1.1.2' }
rm --recursive $directory
