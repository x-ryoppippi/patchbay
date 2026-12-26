use std/assert
use ../package-app.nu check-output

check-output result dist
check-output result result-nightly
assert error { check-output result ./result }
assert error { check-output result RESULT }
assert error { check-output result result/dist }
assert error { check-output dist/Patchbay.app dist }
assert error { check-output result . }
