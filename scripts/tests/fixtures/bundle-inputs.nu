use std/assert

def --wrapped main [...args: string] {
    assert equal ($args | first) build
    assert ('--print-out-paths' in $args)
    assert ('.#bundle-inputs' in $args)
    print ($env.FILE_PWD | path join inputs)
}
