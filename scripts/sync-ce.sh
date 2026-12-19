#!/usr/bin/env bash
# Sync this fork with COSMIC CE.
#
# 1. Every submodule whose URL points at a $OWNER fork is rebased onto the commit
#    COSMIC CE pins for that component, so the fork's own patches stay on top.
# 2. COSMIC CE's branch is merged into the current branch, the fork URLs are kept
#    in .gitmodules, and the fork submodules are pinned to their rebased heads.
#
# Run from the superproject root on the branch to update. Nothing is pushed unless
# PUSH=1. SYNC_TOKEN, when set, authenticates clones and pushes of the fork repos.
# Problems are written to $PROBLEMS_FILE and make the script exit 1; components that
# fail to rebase keep their previous pin and the rest of the sync still lands.
set -euo pipefail

CE_REPO=${CE_REPO:-https://github.com/krakotay/cosmic-ce.git}
CE_BRANCH=${CE_BRANCH:-master}
OWNER=${OWNER:-benterova}
# Submodules whose URL starts with this prefix are our forks.
FORK_PREFIX=${FORK_PREFIX:-https://github.com/$OWNER/}
PUSH=${PUSH:-0}
SYNC_TOKEN=${SYNC_TOKEN:-}
PROBLEMS_FILE=${PROBLEMS_FILE:-sync-problems.md}

if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "The checkout has uncommitted changes; commit or stash them first." >&2
    exit 2
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
: > "$PROBLEMS_FILE"

problem() {
    printf -- '- %s\n' "$*" | tee -a "$PROBLEMS_FILE" >&2
}

auth_url() {
    # auth_url URL -> the URL, with the token added for GitHub HTTPS URLs.
    if [[ -n "$SYNC_TOKEN" && "$1" == https://github.com/* ]]; then
        printf 'https://x-access-token:%s@%s' "$SYNC_TOKEN" "${1#https://}"
    else
        printf '%s' "$1"
    fi
}

git fetch --quiet "$CE_REPO" "$CE_BRANCH"
ce=$(git rev-parse FETCH_HEAD)
echo "COSMIC CE $CE_BRANCH is at $ce"

# Submodule names whose URL is one of our forks.
mapfile -t fork_names < <(
    git config -f .gitmodules --get-regexp '^submodule\..*\.url$' |
        awk -v prefix="$FORK_PREFIX" 'index($2, prefix) == 1 {
            name = $1; sub(/^submodule\./, "", name); sub(/\.url$/, "", name); print name
        }'
)

declare -A new_pin fork_url
for name in "${fork_names[@]}"; do
    path=$(git config -f .gitmodules "submodule.$name.path")
    url=$(git config -f .gitmodules "submodule.$name.url")
    fork_url[$name]=$url
    repo=${url#"$FORK_PREFIX"}
    repo=${repo%.git}
    old_pin=$(git ls-tree HEAD "$path" | awk '{print $3}')
    new_pin[$name]=$old_pin

    ce_url=$(git config --blob "$ce:.gitmodules" "submodule.$name.url" || true)
    ce_branch=$(git config --blob "$ce:.gitmodules" "submodule.$name.branch" || echo master)
    ce_pin=$(git ls-tree "$ce" "$path" | awk '{print $3}')
    if [[ -z "$ce_url" || -z "$ce_pin" ]]; then
        problem "\`$path\`: COSMIC CE no longer has this component. Kept $old_pin."
        continue
    fi

    echo "== $path: CE pins $ce_pin from $ce_url"
    dir="$work/$name"
    git clone --quiet --filter=blob:none --branch master "$(auth_url "$url")" "$dir"
    git -C "$dir" fetch --quiet "$ce_url" "$ce_branch" ||
        git -C "$dir" fetch --quiet "$ce_url" "$ce_pin"
    if ! git -C "$dir" cat-file -e "$ce_pin^{commit}" 2>/dev/null; then
        git -C "$dir" fetch --quiet "$ce_url" "$ce_pin"
    fi
    fork_head=$(git -C "$dir" rev-parse HEAD)

    if git -C "$dir" merge-base --is-ancestor "$ce_pin" HEAD; then
        echo "   fork master already contains the CE pin"
    elif git -C "$dir" rebase --quiet "$ce_pin"; then
        echo "   rebased $(git -C "$dir" rev-list --count "$ce_pin..HEAD") fork commit(s) onto the CE pin"
        if [[ "$PUSH" == 1 ]]; then
            git -C "$dir" push --quiet --force-with-lease="master:$fork_head" origin HEAD:master
        fi
    else
        git -C "$dir" rebase --abort
        problem "\`$path\`: fork patches conflict with COSMIC CE's $ce_pin. Kept $old_pin. Rebase \`$repo\` master onto it by hand."
        continue
    fi
    new_pin[$name]=$(git -C "$dir" rev-parse HEAD)
done

# Merge COSMIC CE. Conflicts in .gitmodules and fork submodules are resolved below.
if git merge-base --is-ancestor "$ce" HEAD; then
    echo "Already up to date with COSMIC CE."
else
    git merge --no-ff --no-commit -m "Merge COSMIC CE $CE_BRANCH ($(git rev-parse --short "$ce"))" "$ce" || true
    if git diff --name-only --diff-filter=U | grep -qx .gitmodules; then
        git checkout --theirs .gitmodules
    fi
fi

for name in "${fork_names[@]}"; do
    path=$(git config -f .gitmodules "submodule.$name.path")
    git config -f .gitmodules "submodule.$name.url" "${fork_url[$name]}"
    git update-index --add --cacheinfo "160000,${new_pin[$name]},$path"
done
git add .gitmodules

unmerged=$(git diff --name-only --diff-filter=U)
if [[ -n "$unmerged" ]]; then
    git merge --abort || git reset --quiet --merge
    problem "Merging COSMIC CE $ce conflicts in: $(tr '\n' ' ' <<< "$unmerged"). Nothing was merged."
    exit 1
fi

if git rev-parse -q --verify MERGE_HEAD >/dev/null; then
    git commit --quiet --no-edit
elif ! git diff --cached --quiet; then
    git commit --quiet -m "Pin rebased fork components"
else
    echo "Nothing to commit."
fi

if [[ "$PUSH" == 1 ]]; then
    git push --quiet origin HEAD
fi

[[ ! -s "$PROBLEMS_FILE" ]]
