use std/assert
use ../package-app.nu [check-output select-icon]
use ./fixture.nu install-command

check-output result dist
check-output result result-nightly
assert error { check-output result ./result }
assert error { check-output result RESULT }
assert error { check-output result result/dist }
assert error { check-output dist/Patchbay.app dist }
assert error { check-output result . }

let tmp = mktemp --directory
let bundle = $tmp | path join Patchbay.app
let alias_path = $tmp | path join alias
mkdir $bundle
^ln -s $bundle $alias_path
check-output $bundle ($tmp | path join unrelated)
assert error { check-output $bundle ($alias_path | path join new dist) }

let inputs = $tmp | path join inputs
mkdir $inputs
'stable' | save ($inputs | path join patchbay.icns)
'nightly' | save ($inputs | path join patchbay-nightly.icns)
install-command scripts/tests/fixtures/bundle-inputs.nu ($tmp | path join nix)
with-env {PATH: ($env.PATH | prepend $tmp)} {
    for case in [
        [channel, selected, other];
        [stable, patchbay, patchbay-nightly]
        [nightly, patchbay-nightly, patchbay]
    ] {
        let resources = $bundle | path join $case.channel
        mkdir $resources
        let target = $resources | path join $"($case.selected).icns"
        let unused = $resources | path join $"($case.other).icns"
        for current in [null existing] {
            if $current != null { $current | save --force $target }
            'unused' | save $unused
            assert equal (select-icon $resources $case.channel) $case.selected
            assert equal (ls $resources | length) 1
            assert equal (open --raw $target) ($current | default $case.channel)
        }
    }
}
rm --recursive $tmp
