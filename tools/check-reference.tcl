# tclsh tools/check-reference.tcl [HEADER]: compares the reference with the
# code. It reads files only, and it exits with 1 when a check fails.
# HEADER replaces include/charttable.h, for a test of this script.
#
# The script removes the comments of the header and reads its declarations.
# It reads the entries of docs/reference/*.tcl as Tcl lists, and runs none.
#
# 1. Each function of the header has one entry, and each entry has a
#    function. The synopsis of the entry is the prototype of the header.
# 2. An entry has a summary, a description, a row for each named parameter,
#    and the result when the function has one.
# 3. The names in `see` are entries, and the names in `status` are in the
#    header.
# 4. Each other name of the header (a struct, an enum, a callback type, a
#    constant, and a member of a struct) is code in docs/docs/c-api.md. So
#    is each function that src/capi.zig exports and the header does not have.
# 5. Each Zig signature of an entry is in a file of src/.
# 6. Each public function of the Zig type Map (src/map_object.zig) is in the
#    Zig part of an entry, or is code in docs/docs/zig-api.md.

set root [file dirname [file dirname [file normalize [info script]]]]
set bad 0
proc fail {text} {
    puts "FAIL $text"
    incr ::bad
}
proc slurp {path} {
    set ch [open $path]
    fconfigure $ch -encoding utf-8
    set text [read $ch]
    close $ch
    return $text
}
# TEXT with each run of white space as one space, and with no space next to
# a bracket, so that a line break in a declaration makes no difference.
proc squeeze {text} {
    set text [regsub -all {\s+} [string trim $text] " "]
    regsub -all { ?([(),]) ?} $text {\1}
}
# The commands of TEXT as lists of words, as docs/fm/reference.tcl reads them.
proc commands {text} {
    set out {}
    set buf ""
    foreach line [split $text \n] {
        if {$buf eq ""} {
            set t [string trim $line]
            if {$t eq "" || [string index $t 0] eq "#"} continue
            set buf $line
        } else {
            append buf \n $line
        }
        if {[info complete $buf\n]} {
            lappend out [string trim $buf]
            set buf ""
        }
    }
    if {$buf ne ""} {error "a brace has no pair: [string range $buf 0 60]"}
    return $out
}
# Whether NAME is in a code span or a code block of the page PAGE.
proc named {page name} {
    regexp "(^|\[^A-Za-z0-9_\])$name\($|\[^A-Za-z0-9_\])" $page
}
# The code of a page: its code blocks and its code spans.
proc codeOf {text} {
    set out ""
    foreach {- block} [regexp -all -inline {\n```[^\n]*\n(.*?)\n```} $text] {append out $block \n}
    set text [regsub -all {\n```[^\n]*\n.*?\n```} $text \n]
    foreach {- span} [regexp -all -inline {`([^`\n]+)`} $text] {append out $span \n}
    return $out
}

# The header: its functions, and its other names.

set header [file join $root include/charttable.h]
if {[llength $argv]} {set header [lindex $argv 0]}
set text [regsub -all {/\*.*?\*/} [slurp $header] " "]
set constants [lmap {- name} [regexp -all -inline {#define[ \t]+(CHARTTABLE_[A-Z0-9_]+)[ \t]+[^ \t\n]} $text] {set name}]
set code [regsub -all -line {^[ \t]*#.*$} $text ""]

set types {}
set members {}
foreach {all kind body name} [regexp -all -inline {typedef\s+(struct|enum)\s*\{([^{}]*)\}\s*(\w+)\s*;} $code] {
    lappend types $name
    if {$kind eq "enum"} {
        foreach {- value} [regexp -all -inline {(\w+)\s*=} $body] {lappend constants $value}
    } else {
        foreach field [split $body ";"] {
            foreach part [split $field ,] {
                if {[regexp {(\w+)\s*$} $part - member]} {lappend members $member}
            }
        }
    }
}
foreach {all name} [regexp -all -inline {typedef\s+struct\s+\w+\s+(\w+)\s*;} $code] {lappend types $name}
foreach {all name} [regexp -all -inline {typedef\s+[^;{}()]*\(\s*\*\s*(\w+)\s*\)\s*\([^;]*\)\s*;} $code] {lappend types $name}
set code [regsub -all {typedef[^;{}]*(\{[^{}]*\})?[^;{}]*;} $code ""]

set functions [dict create]
foreach {all result name params} [regexp -all -inline {(\w[\w \t*]*?[ \t*])(charttable_\w+)\s*\(([^()]*)\)\s*;} $code] {
    dict set functions $name [list [string trim $result] $params [squeeze $all]]
}
if {![dict size $functions]} {fail "no function in $header"}

# The source of the Zig API.

set zig ""
set dirs [list [file join $root src]]
while {[llength $dirs]} {
    set dirs [lassign $dirs dir]
    lappend dirs {*}[glob -nocomplain -types d -directory $dir *]
    foreach f [lsort [glob -nocomplain -types f -directory $dir *.zig]] {append zig [slurp $f] \n}
}
set zig [squeeze $zig]

# The entries.

set entries [dict create]
set zigText ""
foreach f [lsort [glob -directory [file join $root docs/reference] *.tcl]] {
    set where [file tail $f]
    foreach c [commands [slurp $f]] {
        lassign $c word name body
        if {$word ne "command"} {fail "$where: an unknown declaration: $word"; continue}
        if {[dict exists $entries $name]} {fail "$name: a second entry in $where"; continue}
        dict set entries $name [commands $body]
    }
}

dict for {name body} $entries {
    if {![dict exists $functions $name]} {
        fail "$name: an entry, and no function in the header"
        continue
    }
    lassign [dict get $functions $name] result params prototype
    set has [dict create]
    foreach c $body {
        set value [lindex $c 1]
        dict lappend has [lindex $c 0] $value
        switch -- [lindex $c 0] {
            status {
                if {$value ni $constants} {fail "$name: the status $value is not in the header"}
            }
            see {
                foreach s $value {
                    if {![dict exists $entries $s]} {fail "$name: see names $s, which has no entry"}
                }
            }
            zig {
                foreach z [commands $value] {
                    if {[lindex $z 0] ne "synopsis"} continue
                    append zigText [lindex $z 1] \n
                    if {[string first [squeeze [lindex $z 1]] $zig] < 0} {
                        fail "$name: this Zig signature is not in src/: [squeeze [lindex $z 1]]"
                    }
                }
            }
        }
    }
    if {![dict exists $has synopsis]} {
        fail "$name: no synopsis"
    } elseif {[squeeze [lindex [dict get $has synopsis] 0]] ne $prototype} {
        fail "$name: the synopsis is different from the header: $prototype"
    }
    foreach key {group summary description} {
        if {![dict exists $has $key]} {fail "$name: no $key"}
    }
    if {$result ne "void" && ![dict exists $has returns]} {fail "$name: no returns"}
    set rows {}
    if {[dict exists $has argument]} {set rows [dict get $has argument]}
    foreach p [split $params ,] {
        # A parameter with no name ends in "*" or is one word.
        if {![regexp {[\s*](\w+)\s*$} $p - param] || ![regexp {\w[\s*]+\w+\s*$} $p]} continue
        if {[regexp {^\s*const\s+\w+\s*$} $p]} continue
        if {$param ni $rows} {fail "$name: no row for the argument $param"}
    }
}
dict for {name -} $functions {
    if {![dict exists $entries $name]} {fail "$name: no entry in docs/reference"}
}

# The other names, on the page of the C API.

set page [codeOf [slurp [file join $root docs/docs/c-api.md]]]
foreach name [lsort -unique [concat $types $constants $members]] {
    if {![named $page $name]} {fail "$name: the header has it, and docs/docs/c-api.md does not"}
}
set capi [slurp [file join $root src/capi.zig]]
foreach {- name} [regexp -all -inline -line {^export fn (\w+)\(} $capi] {
    if {![dict exists $functions $name] && ![named $page $name]} {
        fail "$name: src/capi.zig exports it, and docs/docs/c-api.md does not name it"
    }
}

# The public functions of the Zig type Map.

set page [codeOf [slurp [file join $root docs/docs/zig-api.md]]]
set map [slurp [file join $root src/map_object.zig]]
regexp {\npub const Map = struct \{\n(.*?)\n\};\n} $map - map
set methods [lmap {- name} [regexp -all -inline -line {^    pub fn (\w+)\(} $map] {set name}]
if {![llength $methods]} {fail "no public function of Map in src/map_object.zig"}
foreach name $methods {
    if {![named $zigText $name] && ![named $page $name]} {
        fail "Map.$name: no entry has it, and docs/docs/zig-api.md does not name it"
    }
}

if {$bad} {
    puts "$bad faults"
    exit 1
}
puts "ok: [dict size $functions] functions, [llength [lsort -unique $types]] types, [llength $constants] constants, and [llength $methods] functions of the Zig type Map are in the reference"
