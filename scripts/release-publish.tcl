# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Publishes the draft of a release, when the owner has signed it. The job
# "publish" of .github/workflows/release.yml runs it after the owner has
# approved the run. It is the one place that makes a release public.
#
#   tclsh scripts/release-publish.tcl VERSION COMMIT ?--repo OWNER/NAME?
#
# 1. The environment `release` of the repository must have a required
#    reviewer. GitHub makes an environment that a workflow names, with no
#    rule in it, and lets the job through at once.
# 2. The tag vVERSION must be at COMMIT, the commit of the run, and the
#    release must be a draft.
# 3. It downloads the files of the draft. Each one needs a build
#    attestation of release.yml for this tag at COMMIT, so the signed
#    files of another release do not pass. SHA256SUMS.sig must be a
#    signature of the owner, and each file must match SHA256SUMS
#    (scripts/release-verify.zig).
# 4. It publishes the draft: a version with a suffix, as 1.0.0-alpha1, as
#    a prerelease, and another one as the latest release. It compares the
#    files of the release and the tag with what it checked, before and
#    after. After a difference, the release is a draft again.
#
# It needs gh with a token that can write the release, and zig.
# Exit status: 0 on success, 1 on a failed check, 2 on a wrong call.

set root [file dirname [file dirname [file normalize [info script]]]]
cd $root
source $root/scripts/release-draft.tcl

set work ""
proc cleanup {} { if {$::work ne ""} { catch {file delete -force $::work} } }
proc die {msg} {
    puts stderr "release-publish.tcl: $msg"
    cleanup
    exit 1
}

set repo beetlebugorg/charttable
if {[llength $argv] == 4 && [lindex $argv 2] eq "--repo"} { set repo [lindex $argv 3]; set argv [lrange $argv 0 1] }
lassign $argv version commit
if {[llength $argv] != 2 || ![regexp {^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$} $version] || ![regexp {^[0-9a-f]{40}$} $commit]} {
    puts stderr "usage: tclsh scripts/release-publish.tcl VERSION COMMIT ?--repo OWNER/NAME?"
    exit 2
}
set tag v$version

set n [gh api repos/$repo/environments/release --jq {[.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]?] | length}]
if {![string is integer -strict $n] || $n < 1} { die "the environment `release` has no required reviewer, so nobody approved this run" }

if {[catch {tagCommit $repo $tag} now]} { die "cannot read the commit of $tag: $now" }
if {$now ne $commit} { die "the tag $tag is at $now, and this run is of $commit" }
if {[gh release view $tag -R $repo --json isDraft -q .isDraft] ne "true"} { die "the release $tag is not a draft" }

set work [string trim [exec mktemp -d]]
set dl $work/dl
file mkdir $dl
run gh release download $tag -R $repo -D $dl
if {![file isfile $dl/SHA256SUMS]} { die "the draft has no SHA256SUMS" }
if {![file isfile $dl/SHA256SUMS.sig]} { die "the draft has no SHA256SUMS.sig: run scripts/release-sign.tcl $version, then run this job again" }
attested $dl $repo $tag $commit
run zig run scripts/release-verify.zig -- $dl

set checked [filesOf $dl]
if {![sameDraft $repo $tag $commit $checked "before the publish"]} { die "the draft $tag is not what was checked: it stays a draft" }
# A version with a suffix is a prerelease, as before the signature.
if {[string first - $version] >= 0} {
    run gh release edit $tag -R $repo --draft=false --prerelease
} else {
    run gh release edit $tag -R $repo --draft=false --latest
}
if {![sameDraft $repo $tag $commit $checked "after the publish"]} {
    if {[catch {exec gh release edit $tag -R $repo --draft=true} err]} {
        die "the release $tag is PUBLISHED and is not what was checked, and it did not go back to a draft: make it a draft by hand now ($err)"
    }
    die "the published release $tag is not what was checked: it is a draft again"
}
puts "published $tag"
cleanup
