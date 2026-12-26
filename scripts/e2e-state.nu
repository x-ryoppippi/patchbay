export const CAPTURES = [
    airpods-controls
    selected-speakers
    restored-priority
    reordered
    shortcuts-held
    lid-closed
    connecting
    connected
    display-resolution
    settings-version
]

export def check-bundle [identifier: string, executable: string, fixture_version: string] {
    if $identifier != 'com.ryoppippi.patchbay' or $executable != 'patchbay' or $fixture_version != '1' {
        error make {msg: 'The app does not support this Patchbay fixture suite'}
    }
}

export def check-evidence [captures: path, version: string, log: string] {
    const header = 0x[89 50 4E 47 0D 0A 1A 0A 00 00 00 0D 49 48 44 52]
    const end = 0x[00 00 00 00 49 45 4E 44 AE 42 60 82]
    let nightly = $version | parse --regex '-nightly\.\d+\+(?<revision>[0-9a-f]+)$' | get revision?.0?
    let label = if $nightly == null { $'Version ($version)' } else { $'Nightly ($nightly)' }
    if $label not-in ($log | lines) { error make {msg: $'Missing Settings label ($label)'} }
    for name in $CAPTURES {
        let path = $captures | path join $'($name).png'
        let png = open --raw $path
        if not ($png | bytes starts-with $header) or not ($png | bytes ends-with $end) {
            error make {msg: $'Missing or invalid screenshot ($name)'}
        }
    }
}
