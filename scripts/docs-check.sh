#!/usr/bin/env bash
# Checks the pages of the docs and the entries of the reference. The docs
# workflow runs it before the build of the site.
#
# 1. A heading must not start with a written number, such as "## 1. Build":
#    the site numbers the headings itself, so the page would show two
#    numbers. Lines in fenced code blocks do not count.
# 2. Each function of include/charttable.h has one entry in
#    docs/reference/*.tcl, and each entry has a function in the header.
#
#   scripts/docs-check.sh
set -euo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
bad=0

faults=$(find docs README.md -name '*.md' -print0 |
    xargs -0 awk '
        FNR == 1 { fence = 0 }
        /^ *(```|~~~)/ { fence = !fence; next }
        !fence && /^#+ +[0-9]+[.)] / { print FILENAME ":" FNR ": " $0 }
    ')
if [ -n "$faults" ]; then
    echo "$faults"
    echo "A heading starts with a written number. The site numbers the headings: remove the number."
    bad=1
else
    echo "ok: no heading starts with a written number"
fi

# A prototype starts in the first column. A typedef and a comment do not
# count.
header=$(grep -E '^[a-z]' include/charttable.h | grep -v '^typedef' |
    grep -oE 'charttable_[a-z0-9_]+\(' | tr -d '(' | sort)
entries=$(cat docs/reference/*.tcl | awk '$1 == "command" { print $2 }' | sort)
if [ -z "$header" ]; then
    echo "The check found no function in include/charttable.h."
    bad=1
fi
missing=$(comm -23 <(echo "$header") <(echo "$entries" | uniq))
extra=$(comm -13 <(echo "$header") <(echo "$entries"))
if [ -n "$missing" ]; then
    echo "$missing" | sed 's/$/: no entry in docs\/reference/'
    bad=1
fi
if [ -n "$extra" ]; then
    echo "$extra" | sed 's/$/: a second entry, or no function in include\/charttable.h/'
    bad=1
fi
if [ -z "$missing$extra" ]; then
    echo "ok: $(echo "$header" | wc -l | tr -d ' ') functions of the header have an entry"
fi
exit $bad
