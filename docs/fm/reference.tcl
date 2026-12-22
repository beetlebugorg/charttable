# The plugin of the reference of charttable for Flight Manual (site.fm).
#
# The hook pages reads each file docs/reference/*.tcl and adds a page for
# each entry, and the index page reference/. The format of an entry is in
# docs/reference/README.md. The plugin reads a file as data: a file is a
# list of commands, and each command is a list of words. It runs no code
# of a file.
#
# The page of an entry is reference/SLUG/, where SLUG is the name with
# each run of other characters than letters, digits, "_", and "-" as one
# "-". The key `reference` of site.fm gives the same pages to the search.

package require ztcl::markdown

proc esc {s} { string map {& &amp; < &lt; > &gt; \" &quot;} $s }

proc slug {name} {
    string trim [regsub -all {[^A-Za-z0-9_-]+} $name -] -
}

# The commands of TEXT: a list of lists of words. A line that starts with
# "#" outside a command is a comment.
proc commands {text} {
    set out {}
    set buf ""
    foreach line [split $text \n] {
        if {$buf eq ""} {
            set t [string trim $line]
            if {$t eq "" || [string index $t 0] eq "#"} { continue }
            set buf $line
        } else {
            append buf \n $line
        }
        if {[info complete $buf\n]} {
            lappend out [string trim $buf]
            set buf ""
        }
    }
    return $out
}

# The text of a block with the common indent of its lines removed.
proc dedent {text} {
    set lines [split [string trim $text \n] \n]
    set min 1000
    foreach l $lines {
        if {[string trim $l] eq ""} { continue }
        regexp {^ *} $l sp
        set min [expr {min($min, [string length $sp])}]
    }
    if {$min == 1000} { set min 0 }
    join [lmap l $lines { string range $l $min end }] \n
}

# The alerts of GitHub, as the build of Flight Manual gives them
# (fm::build::alerts): a quote that starts with [!NOTE] or [!WARNING]
# gets the class "alert KIND" and a title.
proc alerts {body} {
    set out ""
    while {[regexp -indices {<blockquote>\n<p>\[!(NOTE|WARNING)\](?:\n|(</p>\n))} $body all kind only]} {
        lassign $all s e
        set k [string range $body {*}$kind]
        append out [string range $body 0 [expr {$s - 1}]]
        append out "<blockquote class=\"alert [string tolower $k]\">\n<p class=\"alert-title\">[string totitle $k]</p>\n"
        if {[lindex $only 0] < 0} { append out <p> }
        set body [string range $body [expr {$e + 1}] end]
    }
    return $out$body
}

proc md {text} { alerts [ztcl::markdown html [dedent $text] -ids 0] }

# The text of the summary of BODY, or of a key of BODY.
proc field {body key} {
    foreach c [commands $body] {
        if {[lindex $c 0] eq $key} { return [lindex $c 1] }
    }
    return ""
}

proc table {cols rows} {
    if {![llength $rows]} { return "" }
    set h "<div class=\"table\"><table>\n<thead><tr>"
    foreach c $cols { append h "<th scope=\"col\">[esc $c]</th>" }
    append h "</tr></thead>\n<tbody>\n"
    foreach r $rows { append h "<tr>[join [lmap c $r { string cat <td> $c </td> }] {}]</tr>\n" }
    append h "</tbody>\n</table></div>\n"
}

proc block {lang text} {
    return "<pre><code class=\"language-$lang\">[esc [dedent $text]]</code></pre>\n"
}

# The HTML of the page of one entry: NAME and the commands of its BODY.
proc entry {name body} {
    set syn {}
    set desc ""
    set args {}
    set stats {}
    set exs ""
    set returns ""
    set see {}
    foreach c [commands $body] {
        switch -- [lindex $c 0] {
            synopsis { lappend syn [dedent [lindex $c 1]] }
            description { set desc [md [lindex $c 1]] }
            argument { lappend args [list "<code>[esc [lindex $c 1]]</code>" [md [field [lindex $c 2] summary]]] }
            returns { set returns [md [lindex $c 1]] }
            status { lappend stats [list "<code>[esc [lindex $c 1]]</code>" [md [lindex $c 2]]] }
            code { append exs [block [lindex $c 1] [lindex $c 2]] }
            see { set see [lindex $c 1] }
        }
    }
    set h "<h2 id=\"synopsis\">Synopsis</h2>\n"
    append h [block c [join $syn \n]]
    if {$desc ne ""} { append h "<h2 id=\"description\">Description</h2>\n$desc" }
    if {[llength $args]} { append h "<h2 id=\"arguments\">Arguments</h2>\n" [table {Argument Description} $args] }
    if {$returns ne ""} { append h "<h2 id=\"returns\">Returns</h2>\n$returns" }
    if {[llength $stats]} { append h "<h2 id=\"errors\">Errors</h2>\n" [table {Status Description} $stats] }
    if {$exs ne ""} { append h "<h2 id=\"examples\">Examples</h2>\n$exs" }
    # An entry with a key zig shows its C form and its Zig form in two tabs
    # of the tab group of Flight Manual. The tab C comes first and is open.
    # The ids of the headings of the tab Zig start with "zig-".
    set zig [lindex [lsearch -inline -index 0 [commands $body] zig] 1]
    if {$zig ne ""} {
        set id "lang-[slug $name]"
        set h "<div class=\"tabs ref-langs\"><input type=\"radio\" name=\"$id\" id=\"$id-c\" data-tab=\"C\" checked><label for=\"$id-c\">C</label><div class=\"tab\">$h</div><input type=\"radio\" name=\"$id\" id=\"$id-zig\" data-tab=\"Zig\"><label for=\"$id-zig\">Zig</label><div class=\"tab\">[zigForm $zig]</div></div>\n"
    }
    set h "<h1 id=\"top\"><code>[esc $name]</code></h1>\n[md [field $body summary]]$h"
    if {[llength $see]} {
        append h "<h2 id=\"see-also\">See also</h2>\n<p>"
        append h [join [lmap s $see { string cat "<a href=\"../[slug $s]/\"><code>" [esc $s] "</code></a>" }] ", "]
        append h "</p>\n"
    }
    return $h
}

# The HTML of the Zig form of an entry: the body of its key zig. A body with
# the key none has no Zig function: its text says why.
proc zigForm {body} {
    set none [field $body none]
    if {$none ne ""} {
        return "<p class=\"ref-none\"><strong>No Zig form.</strong></p>\n[md $none]"
    }
    set syn {}
    foreach c [commands $body] {
        if {[lindex $c 0] eq "synopsis"} { lappend syn [dedent [lindex $c 1]] }
    }
    set h "<h2 id=\"zig-synopsis\">Synopsis</h2>\n[block zig [join $syn \n\n]]"
    set d [field $body description]
    if {$d ne ""} { append h "<h2 id=\"zig-description\">Description</h2>\n[md $d]" }
    set ex [field $body code]
    if {$ex ne ""} { append h "<h2 id=\"zig-example\">Example</h2>\n[block zig $ex]" }
    return $h
}

proc pages {list} {
    set groups {}
    set order {}
    foreach f [lsort [fm::files docs/reference]] {
        if {![string match *.tcl $f]} { continue }
        foreach c [commands [fm::read $f]] {
            if {[lindex $c 0] ne "command"} { continue }
            lassign $c - name body
            set group [field $body group]
            if {![dict exists $groups $group]} { lappend order $group }
            dict lappend groups $group [list $name [field $body summary]]
            set syn [string trim [regsub -all {\s+} [field $body synopsis] " "]]
            lappend list [dict create src "" page reference/[slug $name]/ group "API reference" label $name \
                body [entry $name $body] title $name menu 0 open 1 \
                description [string trim [regsub -all {\s+} [field $body summary] " "]] \
                kind Reference usage $syn]
        }
    }
    # The index of all entries comes first in the menu, then one page for
    # each group.
    set h "<h1 id=\"reference\">API reference</h1>\n"
    append h "<p>This reference has one entry for each function of the C API (<code>include/charttable.h</code>). The format of an entry is in <a href=\"https://github.com/beetlebugorg/charttable/blob/main/docs/reference/README.md\">docs/reference/README.md</a>.</p>\n"
    set secs {}
    foreach g $order {
        set title [regsub {^c:} $g ""]
        set page [string tolower [slug $g]]
        set rows [lmap e [dict get $groups $g] {
            lassign $e name sum
            list "<a href=\"../[slug $name]/\"><code>[esc $name]</code></a>" [md $sum]
        }]
        set head {Function Description}
        set sh "<h1 id=\"[slug $g]\">[esc $title]</h1>\n[table $head $rows]"
        lappend secs [dict create src "" page reference/$page/ group "API reference" label $title \
            title "$title (API)" body $sh description "The functions of the C API: [string tolower $title]."]
        append h "<h2 id=\"[slug $g]\"><a href=\"$page/\">[esc $title]</a></h2>\n"
        append h [table $head [lmap r $rows { lreplace $r 0 0 [string map {{href="../} {href="}} [lindex $r 0]] }]]
    }
    set idx [dict create src "" page reference/ group "API reference" label "All functions" body $h \
        description "The functions of the C API of charttable."]
    # The reference goes after the guides: before the first page of the
    # group More, else at the end of the menu.
    set at [lsearch -exact [lmap p $list { dict get $p group }] More]
    set add [linsert $secs 0 $idx]
    if {$at < 0} { lappend list {*}$add } else { set list [linsert $list $at {*}$add] }
    return $list
}
