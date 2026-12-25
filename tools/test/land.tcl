# Tests of tools/land.tcl on a bare origin in a temp folder, with the fake
# checks of CHARTTABLE_LAND_FAKE:
#
# - a branch on the newest main lands as a fast-forward: main is the tip of
#   the author, with no commit of the lander;
# - the branches land one at a time; a branch behind the newest main does
#   not land, and its author brings it onto main, and then it lands;
# - a branch that holds the author's own signed merge lands as that merge,
#   with no commit of the lander;
# - a failed check keeps the branch, and main does not move;
# - an infra fault stops the land;
# - a Zig that does not run stops the land before the first check;
# - a failure of test counts also when test fails on main.
#
#   tclsh tools/test/land.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] charttable-land-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {puts "FAIL $name: got {$got}, want {$want}"; incr ::fails} else {puts "ok   $name"}
}
proc readFile {path} {set f [open $path]; set t [read $f]; close $f; return $t}
proc wfile {path text} {file mkdir [file dirname $path]; set f [open $path w]; puts -nonewline $f $text; close $f}
proc g {args} {exec git -C $::wc {*}$args 2>@1}

set origin [file join $tmp origin.git]
set wc [file join $tmp wc]
exec git init -q --bare -b main $origin
exec git clone -q $origin $wc 2>@1
g config user.name Test
g config user.email test@example.org
file mkdir $wc/tools
file copy [file join $top tools land.tcl] $wc/tools/land.tcl
wfile $wc/src/a.zig "// a\n"
g add -A
g commit -q -m Start
g push -q origin main

proc branch {name files} {
    g fetch -q origin
    g checkout -q -B work origin/main
    foreach {p t} $files {wfile $::wc/$p $t}
    g add -A
    g commit -q -m "Change $name"
    g push -q -f origin work:refs/heads/$name
    g fetch -q origin
    g rev-parse origin/$name
}
proc land {args} {
    set rc [catch {exec tclsh $::wc/tools/land.tcl {*}$args 2>@1} out]
    list $rc $out
}
proc heads {} {lsort [lmap l [split [g ls-remote --heads origin land/*] \n] {string range [lindex $l 1] 16 end}]}
proc onMain {path} {g fetch -q origin; expr {![catch {g cat-file -e origin/main:$path}]}}
# The author brings a pending branch onto the newest main: a clean rebase, as
# the fast-forward lander asks for. A branch that conflicts on the rebase
# stays behind.
proc rebasePending {} {
    g fetch -q origin
    foreach b [heads] {
        g checkout -q -B reb origin/land/$b
        if {[catch {exec git -C $::wc -c rerere.enabled=false rebase origin/main 2>@1}]} {
            catch {exec git -C $::wc rebase --abort 2>@1}
            continue
        }
        g push -q -f origin reb:refs/heads/land/$b
    }
    g checkout -q main
}

# A Zig of our own in ZIG: `$ZIG version` of the lander runs it with sh.
# bad makes it end with 127, as a broken link does.
set fakezig [file join $tmp bin zig]
proc fakeZig {code} {wfile $::fakezig "#!/bin/sh\necho 0.17.0\nexit $code\n"; if {$::tcl_platform(platform) ne "windows"} {file attributes $::fakezig -permissions 0755}}
fakeZig 0
set env(ZIG) $fakezig

set env(CHARTTABLE_LAND_FAKE) 0
set env(DEV_WORKTREES) $tmp
set env(CHARTTABLE_ZIG_CACHE) [file join $tmp cache]
set state [file join $wc .git charttable-land]

# 1. A branch on the newest main lands as a fast-forward: main is the tip of
# the author, with no commit of the lander.
set t1 [branch land/a-good [list src/b.zig "// b\n"]]
lassign [land land/a-good] rc out
check "good: exit code" $rc 0
check "good: it lands" [onMain src/b.zig] 1
check "good: main is the tip of the author" [g rev-parse origin/main] $t1
check "good: no merge commit on main" [catch {g rev-parse origin/main^2}] 1
check "good: the branch is gone" [heads] {}

# 2. Two branches cut from the same main land one at a time: the first lands,
# the second is then behind and stays, until its author brings it onto main.
set t2 [branch land/b-one [list src/c.zig "// c\n"]]
after 1100
set t3 [branch land/c-two [list src/d.zig "// d\n"]]
lassign [land land/b-one land/c-two] rc out
check "order: the first lands" [onMain src/c.zig] 1
check "order: the second is behind the new main and stays" [list [onMain src/d.zig] [expr {"c-two" in [heads]}]] {0 1}
check "order: the reason is the newest main" [string match "*not on the newest main*" $out] 1
rebasePending
lassign [land land/c-two] rc out
check "rebased: the second lands, and nothing stays" [list [onMain src/d.zig] [heads]] {1 {}}

# 3. A branch that holds the author's own merge lands as that merge, with no
# commit of the lander: the lander allows a signed merge of origin/main into a
# branch, and main fast-forwards to the author's tip.
g fetch -q origin
g checkout -q -B side origin/main
wfile $wc/src/f.zig "// f\n"
g add -A; g commit -q -m "f"
g checkout -q -B mc origin/main
wfile $wc/src/e.zig "// e\n"
g add -A; g commit -q -m "e"
g merge -q --no-ff -m "Merge side" side
set mc [g rev-parse mc]
g push -q origin mc:refs/heads/land/d-merge
g fetch -q origin
lassign [land land/d-merge] rc out
check "merge in branch: it lands as the author merge" [list [onMain src/e.zig] [onMain src/f.zig] [g rev-parse origin/main]] [list 1 1 $mc]
check "merge in branch: no branch stays" [heads] {}

# 4. A failed check keeps the branch, and main does not move. fmt passed on
# main, so its failure on the branch fails the land.
set bad [branch land/e-bad [list src/g.zig "// g\n"]]
set base [g rev-parse origin/main]
file mkdir $state
wfile $state/main-$base.tsv "fmt ok\n"
set env(CHARTTABLE_LAND_FAKE_FAIL) fmt
lassign [land land/e-bad] rc out
unset env(CHARTTABLE_LAND_FAKE_FAIL)
check "failed: main does not move" [onMain src/g.zig] 0
check "failed: the branch stays" [expr {"e-bad" in [heads]}] 1
check "failed: the reason names the check" [string match "*the checks failed*fmt*" $out] 1
g push -q origin --delete land/e-bad

# 5. An infra fault stops the land, on the branch and on main.
set inf [branch land/f-infra [list src/h.zig "// h\n"]]
set env(CHARTTABLE_LAND_FAKE_FAIL) fmt=infra
lassign [land land/f-infra] rc out
unset env(CHARTTABLE_LAND_FAKE_FAIL)
check "infra: main does not move" [onMain src/h.zig] 0
check "infra: the branch stays" [expr {"f-infra" in [heads]}] 1
g push -q origin --delete land/f-infra

# 6. A Zig that does not run stops the land before the first check, so a
# failure of each check on the branch and on main never lands a branch.
set nz [branch land/g-no-zig [list src/i.zig "// i\n"]]
fakeZig 127
lassign [land land/g-no-zig] rc out
fakeZig 0
check "no zig: main does not move" [onMain src/i.zig] 0
check "no zig: the reason is zig" [list $rc [string match "*version* failed (exit 127)*" $out] [string match "*run 1*" $out]] {1 1 0}
check "no zig: the branch stays" [expr {"g-no-zig" in [heads]}] 1
g push -q origin --delete land/g-no-zig

# 7. test must pass on each branch, also when it fails on main.
set red [branch land/h-red-main [list src/j.zig "// j\n"]]
set base [g rev-parse origin/main]
wfile $state/main-$base.tsv "test fail\n"
set env(CHARTTABLE_LAND_FAKE_FAIL) test
lassign [land land/h-red-main] rc out
unset env(CHARTTABLE_LAND_FAKE_FAIL)
check "red main: main does not move" [onMain src/j.zig] 0
check "red main: it says why" [string match "*test must pass on each branch*" $out] 1
g push -q origin --delete land/h-red-main

if {!$fails} {file delete -force $tmp}
puts [expr {$fails ? "land: $fails failed" : "land: all passed"}]
exit [expr {$fails > 0}]
