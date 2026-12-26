export def install-command [source: path, destination: path] {
    let body = open --raw $source | lines | skip while {|line| $line | str starts-with '#!' }
    $body | prepend $'#!($nu.current-exe) --no-config-file' | str join (char newline) | save $destination
    ^chmod +x $destination
}
