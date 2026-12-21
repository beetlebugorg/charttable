# tclsh tools/conformance.tcl: the expression conformance score must not
# drop (AGENTS.md). The lander runs it for each change of the engine.
#
# The conformance test (src/style/conformance_test.zig) fails when the
# score is below its PASS_FLOOR, so the test check holds the floor. This
# check holds the floor itself: a branch can raise PASS_FLOOR, and it can
# not lower it below the PASS_FLOOR of origin/main.

set root [file dirname [file dirname [file normalize [info script]]]]
set path src/style/conformance_test.zig

proc floorOf {text} {
    if {![regexp {const PASS_FLOOR: usize = (\d+);} $text -> n]} {return ""}
    return $n
}

set ch [open [file join $root $path]]
set here [floorOf [read $ch]]
close $ch
if {[catch {exec git -C $root show origin/main:$path} text]} {
    puts "conformance: no $path on origin/main: nothing to compare"
    exit 0
}
set main [floorOf $text]
if {$here eq "" || $main eq ""} {
    puts "conformance: no PASS_FLOOR in $path"
    exit 1
}
puts "conformance: PASS_FLOOR $here, origin/main $main"
if {$here < $main} {
    puts "conformance: the floor dropped from $main to $here"
    exit 1
}
exit 0
