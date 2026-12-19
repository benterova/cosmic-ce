#!/usr/bin/env bash
# Scenario tests for scripts/sync-ce.sh, using throwaway local git repositories.
#
#   1. Nothing new upstream: the sync commits nothing.
#   2. COSMIC CE changes .gitmodules and CHANGELOG.md and moves a forked component's
#      pin: the fork's patch is rebased onto the new pin, the fork URL survives the
#      .gitmodules conflict, and the CE changes land.
#   3. The fork's patch conflicts with CE's new pin: the sync reports a problem,
#      keeps the old pin, and still merges the rest of CE.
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

    # COSMIC CE superproject pinning the upstream component.
    git init -q "$tmp/ce"
    commit_file "$tmp/ce" CHANGELOG.md "# changelog" "init"
    git -C "$tmp/ce" -c protocol.file.allow=always submodule add -q "$tmp/upstream-comp" comp
    git -C "$tmp/ce" commit -qm "add comp"

    # Our superproject: a clone of CE pointing comp at the fork.
    git clone -q "$tmp/ce" "$tmp/ours"
    git -C "$tmp/ours" config -f .gitmodules submodule.comp.url "$tmp/forks/comp"
    git -C "$tmp/ours" update-index --cacheinfo "160000,$(git -C "$tmp/forks/comp" rev-parse HEAD),comp"
    git -C "$tmp/ours" add .gitmodules
    commit_file "$tmp/ours" FORK.md "fork notes" "fork setup"
}

run_sync() {
    (cd "$tmp/ours" && CE_REPO="$tmp/ce" FORK_PREFIX="$tmp/forks/" PUSH=0 \
        PROBLEMS_FILE="$tmp/problems.md" bash "$script") > "$tmp/sync.log" 2>&1
}

pin() { git -C "$tmp/ours" ls-tree HEAD comp | awk '{print $3}'; }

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

if ((failures)); then
    printf '\n%d check(s) failed. Last sync log:\n' "$failures"
    cat "$tmp/sync.log"
    exit 1
fi
printf '\nAll sync checks passed.\n'
