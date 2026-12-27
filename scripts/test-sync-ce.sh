#!/usr/bin/env bash
# Scenario tests for scripts/sync-ce.sh, using throwaway local git repositories.
#
#   1. Nothing new upstream: the sync commits nothing.
#   2. COSMIC CE changes .gitmodules and CHANGELOG.md and moves a forked component's
#      pin: the fork's patch is rebased onto the new pin, the fork URL survives the
#      .gitmodules conflict, and the CE changes land.
#   3. The fork's patch conflicts with CE's new pin: the sync reports a problem,
#      keeps the old pin, and still merges the rest of CE.
#   4. System76 publishes a release: it is merged into the fork, unchanged components
#      move to it, and later syncs neither repeat it nor go back.
#   5. The release conflicts with a fork: no component moves, and the problem is
#      reported. After a merge by hand, the next sync moves all of them.
#   6. COSMIC CE rewrites its own patches: dropped CE patches do not come back.
#   7. A push that is refused leaves the superproject alone.
#
# Run from the superproject root: bash scripts/test-sync-ce.sh
set -euo pipefail

script=$(realpath "$(dirname "$0")/sync-ce.sh")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always
export GIT_CONFIG_KEY_1=init.defaultBranch GIT_CONFIG_VALUE_1=master

failures=0
pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; failures=$((failures + 1)); }
check() { local name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

commit_file() { # commit_file repo path content message
    mkdir -p "$(dirname "$1/$2")"
    printf '%s\n' "$3" > "$1/$2"
    git -C "$1" add "$2"
    git -C "$1" commit -qm "$4"
}

setup() {
    rm -rf "$tmp"/*
    # Upstream component (what COSMIC CE pins) and our fork of it.
    git init -q "$tmp/upstream-comp"
    commit_file "$tmp/upstream-comp" lib.rs "base" "base"
    git clone -q "$tmp/upstream-comp" "$tmp/forks/comp"
    commit_file "$tmp/forks/comp" patch.rs "our patch" "fork patch"
    git -C "$tmp/forks/comp" config receive.denyCurrentBranch updateInstead

    # A component COSMIC CE and we use unchanged.
    git init -q "$tmp/upstream-plain"
    commit_file "$tmp/upstream-plain" plain.rs "v1" "plain v1"

    # COSMIC CE superproject pinning the upstream component.
    git init -q "$tmp/ce"
    commit_file "$tmp/ce" CHANGELOG.md "# changelog" "init"
    git -C "$tmp/ce" -c protocol.file.allow=always submodule add -q "$tmp/upstream-comp" comp
    git -C "$tmp/ce" submodule add -q "$tmp/upstream-plain" plain
    git -C "$tmp/ce" commit -qm "add components"

    # System76's superproject, with one release that COSMIC CE already contains.
    git clone -q "$tmp/ce" "$tmp/epoch"
    git -C "$tmp/epoch" tag epoch-1.12.0
    git -C "$tmp/epoch" tag epoch-1.99.0-beta1

    # Our superproject: a clone of CE pointing comp at the fork.
    git clone -q "$tmp/ce" "$tmp/ours"
    git -C "$tmp/ours" config -f .gitmodules submodule.comp.url "$tmp/forks/comp"
    git -C "$tmp/ours" update-index --cacheinfo "160000,$(git -C "$tmp/forks/comp" rev-parse HEAD),comp"
    # Spaces and a branch, as in COSMIC CE's file: git config would write a tab.
    printf '    branch = master\n' > "$tmp/branch-line"
    sed -i "\\#url = $tmp/forks/comp#r $tmp/branch-line" "$tmp/ours/.gitmodules"
    git -C "$tmp/ours" add .gitmodules
    commit_file "$tmp/ours" packaging/cosmic-release "1.12.0" "release in use"
    commit_file "$tmp/ours" FORK.md "fork notes" "fork setup"
}

release() { # release VERSION: tag a release with the current upstream heads
    local c
    for c in comp plain; do
        git -C "$tmp/epoch" update-index --cacheinfo "160000,$(git -C "$tmp/upstream-$c" rev-parse HEAD),$c"
    done
    git -C "$tmp/epoch" commit -qm "release $1"
    git -C "$tmp/epoch" tag "epoch-$1"
}

run_sync() {
    (cd "$tmp/ours" && CE_REPO="$tmp/ce" EPOCH_REPO="$tmp/epoch" FORK_PREFIX="$tmp/forks/" PUSH="${1:-0}" \
        PROBLEMS_FILE="$tmp/problems.md" bash "$script") > "$tmp/sync.log" 2>&1
}

pin() { git -C "$tmp/ours" ls-tree HEAD "${1:-comp}" | awk '{print $3}'; }
head_of() { git -C "$tmp/$1" rev-parse HEAD; }
in_use() { git -C "$tmp/ours" show HEAD:packaging/cosmic-release; }
# Pushes to our superproject go to a bare copy, as on GitHub.
with_origin() {
    git clone -q --bare "$tmp/ours" "$tmp/origin"
    git -C "$tmp/ours" remote set-url origin "$tmp/origin"
    git -C "$tmp/ours" push -q -u origin master
}

# 1. Nothing new.
setup
before=$(git -C "$tmp/ours" rev-parse HEAD)
check "no-op sync succeeds" run_sync
check "no-op sync makes no commit" test "$(git -C "$tmp/ours" rev-parse HEAD)" = "$before"

# 2. CE moves the pin, edits .gitmodules and CHANGELOG.md.
setup
commit_file "$tmp/upstream-comp" lib.rs "base v2" "upstream v2"
new_ce_pin=$(git -C "$tmp/upstream-comp" rev-parse HEAD)
git -C "$tmp/ce/comp" pull -q
git -C "$tmp/ce" config -f .gitmodules submodule.comp.branch master
printf -- '- CE entry\n' >> "$tmp/ce/CHANGELOG.md"
git -C "$tmp/ce" commit -qam "CE update"
check "update sync succeeds" run_sync
fork_head=$(git -C "$tmp/forks/comp" rev-parse HEAD) # PUSH=0: fork unchanged
check "fork URL kept in .gitmodules" \
    test "$(git -C "$tmp/ours" config -f .gitmodules submodule.comp.url)" = "$tmp/forks/comp"
check "CE .gitmodules change merged" \
    test "$(git -C "$tmp/ours" config -f .gitmodules submodule.comp.branch)" = master
check "CE CHANGELOG change merged" grep -q "CE entry" "$tmp/ours/CHANGELOG.md"
check "fork notes kept" test -f "$tmp/ours/FORK.md"
check "pin is a rebased commit, not the old fork head" test "$(pin)" != "$fork_head"
check "sync log reports the rebase" grep -q "rebased 1 fork commit" "$tmp/sync.log"
check "rebase target was CE's new pin" grep -q "CE pins $new_ce_pin" "$tmp/sync.log"

# 2b. A dirty checkout is refused before anything is touched.
setup
printf 'stray\n' >> "$tmp/ours/FORK.md"
if run_sync; then fail "dirty checkout is refused"; else pass "dirty checkout is refused"; fi

# 3. The fork patch conflicts with CE's new pin.
setup
old_pin=$(pin)
commit_file "$tmp/upstream-comp" patch.rs "upstream version of the same file" "upstream conflict"
git -C "$tmp/ce/comp" pull -q
printf -- '- CE entry 2\n' >> "$tmp/ce/CHANGELOG.md"
git -C "$tmp/ce" commit -qam "CE update with conflict"
if run_sync; then fail "conflicting sync reports failure"; else pass "conflicting sync reports failure"; fi
check "problem file names the component" grep -q '`comp`' "$tmp/problems.md"
check "old pin kept on conflict" test "$(pin)" = "$old_pin"
check "rest of CE still merged" grep -q "CE entry 2" "$tmp/ours/CHANGELOG.md"

# 4. A System76 release COSMIC CE does not have yet.
setup
with_origin
commit_file "$tmp/upstream-comp" lib.rs "release code" "upstream 1.13"
commit_file "$tmp/upstream-plain" plain.rs "v2" "plain v2"
release 1.13.0
check "release sync succeeds" run_sync 1
check "fork contains the release" git -C "$tmp/forks/comp" merge-base --is-ancestor "$(head_of upstream-comp)" HEAD
check "fork keeps its patch" test "$(git -C "$tmp/forks/comp" show HEAD:patch.rs)" = "our patch"
check "forked component is pinned to the pushed fork" test "$(pin)" = "$(head_of forks/comp)"
check "unchanged component is pinned to the release" test "$(pin plain)" = "$(head_of upstream-plain)"
check "release version recorded" test "$(in_use)" = 1.13.0
check "release is pushed" test "$(git -C "$tmp/origin" rev-parse master)" = "$(head_of ours)"
before=$(head_of ours)
check "second sync succeeds" run_sync 1
check "second sync makes no commit" test "$(head_of ours)" = "$before"
# COSMIC CE changes something else while still on the old release.
git -C "$tmp/upstream-comp" checkout -q -b ce HEAD~1
commit_file "$tmp/upstream-comp" ce.rs "CE fix" "CE fix"
git -C "$tmp/ce/comp" fetch -q origin ce
git -C "$tmp/ce/comp" checkout -q FETCH_HEAD
git -C "$tmp/ce" commit -qam "CE update on the old release"
check "CE update after a release succeeds" run_sync 1
check "CE's fix arrives" git -C "$tmp/forks/comp" cat-file -e HEAD:ce.rs
check "release code stays" test "$(git -C "$tmp/forks/comp" show HEAD:lib.rs)" = "release code"
check "unchanged component does not go back" test "$(pin plain)" = "$(head_of upstream-plain)"
check "release version stays" test "$(in_use)" = 1.13.0

# 5. The release conflicts with the fork's patch.
setup
with_origin
old_pin=$(pin)
old_plain=$(pin plain)
commit_file "$tmp/upstream-comp" patch.rs "System76's own version" "upstream 1.13"
commit_file "$tmp/upstream-plain" plain.rs "v2" "plain v2"
release 1.13.0
if run_sync 1; then fail "conflicting release reports failure"; else pass "conflicting release reports failure"; fi
check "conflict names component and release" grep -q '`comp`.*1.13.0' "$tmp/problems.md"
check "forked component stays" test "$(pin)" = "$old_pin"
check "unchanged component stays too" test "$(pin plain)" = "$old_plain"
check "release version stays on conflict" test "$(in_use)" = 1.12.0
git -C "$tmp/forks/comp" fetch -q "$tmp/upstream-comp" master
git -C "$tmp/forks/comp" merge -q FETCH_HEAD >/dev/null 2>&1 || true
commit_file "$tmp/forks/comp" patch.rs "both" "merge by hand"
check "sync after the merge by hand succeeds" run_sync 1
check "all components move together" \
    test "$(pin) $(pin plain) $(in_use)" = "$(head_of forks/comp) $(head_of upstream-plain) 1.13.0"

# 6. COSMIC CE rewrites its patches: one stays, one is dropped.
setup
base=$(head_of upstream-comp)
commit_file "$tmp/upstream-comp" ce-keep.rs "keep" "CE keep"
commit_file "$tmp/upstream-comp" ce-drop.rs "drop" "CE drop"
git -C "$tmp/ce/comp" pull -q
git -C "$tmp/ce" commit -qam "CE patches"
with_origin
run_sync 1
git -C "$tmp/upstream-comp" checkout -q -b rewritten "$base"
commit_file "$tmp/upstream-comp" other.rs "other" "new upstream base"
commit_file "$tmp/upstream-comp" ce-keep.rs "keep" "CE keep"
git -C "$tmp/ce/comp" fetch -q origin rewritten
git -C "$tmp/ce/comp" checkout -q FETCH_HEAD
git -C "$tmp/ce" commit -qam "CE rewrote its patches"
check "rewritten CE patches sync" run_sync 1
check "our patch is kept" git -C "$tmp/forks/comp" cat-file -e HEAD:patch.rs
if git -C "$tmp/forks/comp" cat-file -e HEAD:ce-drop.rs 2>/dev/null; then
    fail "dropped CE patch stays dropped"
else
    pass "dropped CE patch stays dropped"
fi

# 7. The token may not push to the fork.
setup
with_origin
commit_file "$tmp/upstream-comp" lib.rs "release code" "upstream 1.13"
release 1.13.0
printf '#!/bin/sh\nexit 1\n' > "$tmp/forks/comp/.git/hooks/pre-receive"
chmod +x "$tmp/forks/comp/.git/hooks/pre-receive"
before=$(head_of ours)
if run_sync 1; then fail "refused push reports failure"; else pass "refused push reports failure"; fi
check "refused push is explained" grep -q 'could not push' "$tmp/problems.md"
check "refused push changes nothing here" test "$(head_of ours)" = "$before"

if ((failures)); then
    printf '\n%d check(s) failed. Last sync log:\n' "$failures"
    cat "$tmp/sync.log"
    exit 1
fi
printf '\nAll sync checks passed.\n'
