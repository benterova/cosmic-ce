#!/usr/bin/env bash
# Sync this fork with COSMIC CE and with System76's COSMIC releases.
#
# 1. Every submodule whose URL points at a $OWNER fork gets the commit COSMIC CE pins
#    for it, with the fork's own patches re-applied on top.
# 2. The newest System76 release (epoch-X.Y.Z tag of cosmic-epoch) is added to every
#    component that does not contain it yet: merged into our forks, and pinned
#    directly for components used unchanged. Components of different releases do not
#    mix: if one of them conflicts, none moves to the new release.
# 3. COSMIC CE's branch is merged into the current branch, the fork URLs are kept in
#    .gitmodules, and the submodules are pinned to the results.
#
# packaging/cosmic-release records the System76 release in use. The RPM build uses it
# as the package version.
#
# Run from the superproject root on the branch to update. Nothing is pushed unless
# PUSH=1. SYNC_TOKEN, when set, authenticates clones and pushes of the fork repos.
# Problems are written to $PROBLEMS_FILE and make the script exit 1; components with
# a problem keep their previous pin and the rest of the sync still lands.
set -euo pipefail

CE_REPO=${CE_REPO:-https://github.com/krakotay/cosmic-ce.git}
CE_BRANCH=${CE_BRANCH:-master}
EPOCH_REPO=${EPOCH_REPO:-https://github.com/pop-os/cosmic-epoch.git}
RELEASE_FILE=packaging/cosmic-release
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

ce_base=$(git merge-base HEAD "$ce")

pin_at() { # pin_at TREEISH PATH -> the submodule commit, or nothing
    git ls-tree "$1" "$2" | awk '$2 == "commit" {print $3}'
}

contains() { # contains REPO_DIR DESCENDANT ANCESTOR
    git -C "$1" merge-base --is-ancestor "$3" "$2"
}

fetch_commit() { # fetch_commit REPO_DIR URL COMMIT
    git -C "$1" cat-file -e "$3^{commit}" 2>/dev/null ||
        git -C "$1" fetch --quiet --no-tags "$2" "$3"
}

same_repo() {
    local a=${1%/} b=${2%/}
    [[ "${a%.git}" == "${b%.git}" ]]
}

# The newest System76 release and the commits it pins.
release_tag=$(git ls-remote --tags --refs "$EPOCH_REPO" 'refs/tags/epoch-*' |
    sed 's#.*refs/tags/##' | { grep -E '^epoch-[0-9]+\.[0-9]+\.[0-9]+$' || true; } | sort -V | tail -n 1)
current_release=$(cat "$RELEASE_FILE" 2>/dev/null || true)
release=${release_tag#epoch-}
epoch="$work/epoch.git"
if [[ -n "$release_tag" ]]; then
    git -c advice.detachedHead=false clone --quiet --bare --depth 1 --branch "$release_tag" "$EPOCH_REPO" "$epoch"
    echo "System76's newest release is $release (in use: ${current_release:-none})"
else
    problem "No epoch-X.Y.Z release tag found in $EPOCH_REPO. Followed COSMIC CE only."
fi

release_pin() { # release_pin PATH
    [[ -z "$release_tag" ]] || git -C "$epoch" ls-tree HEAD "$1" | awk '$2 == "commit" {print $3}'
}

release_url() { # release_url PATH
    local key
    key=$(git -C "$epoch" config --blob HEAD:.gitmodules --get-regexp '^submodule\..*\.path$' |
        awk -v path="$1" '$2 == path {print $1; exit}')
    git -C "$epoch" config --blob HEAD:.gitmodules "${key%.path}.url"
}

# Submodule names whose URL is one of our forks.
mapfile -t fork_names < <(
    git config -f .gitmodules --get-regexp '^submodule\..*\.url$' |
        awk -v prefix="$FORK_PREFIX" 'index($2, prefix) == 1 {
            name = $1; sub(/^submodule\./, "", name); sub(/\.url$/, "", name); print name
        }'
)

# Per path: the pin without the new release, and the pin with it.
declare -A pin_without pin_with
# Per fork name.
declare -A fork_url fork_branch fork_has_branch fork_path fork_head
blocked=0
block() {
    blocked=1
    problem "$@"
}

for name in "${fork_names[@]}"; do
    path=$(git config -f .gitmodules "submodule.$name.path")
    url=$(git config -f .gitmodules "submodule.$name.url")
    branch=$(git config -f .gitmodules "submodule.$name.branch" || true)
    fork_has_branch[$name]=$branch
    branch=${branch:-master}
    fork_url[$name]=$url
    fork_branch[$name]=$branch
    fork_path[$name]=$path
    repo=${url#"$FORK_PREFIX"}
    repo=${repo%.git}
    old_pin=$(pin_at HEAD "$path")
    pin_without[$path]=$old_pin
    pin_with[$path]=$old_pin

    ce_url=$(git config --blob "$ce:.gitmodules" "submodule.$name.url" || true)
    ce_branch=$(git config --blob "$ce:.gitmodules" "submodule.$name.branch" || echo master)
    ce_pin=$(pin_at "$ce" "$path")
    if [[ -z "$ce_url" || -z "$ce_pin" ]]; then
        problem "\`$path\`: COSMIC CE no longer has this component. Kept $old_pin."
        continue
    fi

    echo "== $path: CE pins $ce_pin from $ce_url"
    dir="$work/$name"
    git clone --quiet --filter=blob:none --branch "$branch" "$(auth_url "$url")" "$dir"
    git -C "$dir" fetch --quiet "$ce_url" "$ce_branch" || true
    fetch_commit "$dir" "$ce_url" "$ce_pin"
    head=$(git -C "$dir" rev-parse HEAD)
    fork_head[$name]=$head
    rel_pin=$(release_pin "$path")
    [[ -z "$rel_pin" ]] || fetch_commit "$dir" "$(release_url "$path")" "$rel_pin"

    # Step 1: COSMIC CE's commit.
    if contains "$dir" "$head" "$ce_pin"; then
        echo "   fork $branch already contains the CE pin"
    else
        done_with_ce=0
        if [[ -z "$rel_pin" ]] || ! contains "$dir" "$head" "$rel_pin" || contains "$dir" "$ce_pin" "$rel_pin"; then
            # Re-apply only our own patches: not those of CE's previous pin, which CE
            # may have dropped or rewritten, and not System76's commits.
            exclude=()
            old_ce_pin=$(pin_at "$ce_base" "$path")
            if [[ -n "$old_ce_pin" ]] && git -C "$dir" cat-file -e "$old_ce_pin^{commit}" 2>/dev/null; then
                exclude+=("^$old_ce_pin")
            fi
            [[ -z "$rel_pin" ]] || exclude+=("^$rel_pin")
            mapfile -t patches < <(git -C "$dir" rev-list --reverse --no-merges --cherry-pick --right-only \
                "$ce_pin...$head" "${exclude[@]}")
            git -C "$dir" checkout --quiet --detach "$ce_pin"
            if ((${#patches[@]} == 0)) || git -C "$dir" cherry-pick --empty=drop "${patches[@]}" >/dev/null; then
                echo "   rebased ${#patches[@]} fork commit(s) onto the CE pin"
                done_with_ce=1
            else
                git -C "$dir" cherry-pick --abort
                git -C "$dir" checkout --quiet --detach "$head"
            fi
        fi
        # The fork is on a newer release than CE, or its patches need the resolutions
        # recorded in its merges: merge CE instead.
        if ((!done_with_ce)); then
            if git -C "$dir" merge --quiet --no-edit -m "Merge COSMIC CE's $path" "$ce_pin"; then
                echo "   merged the CE pin into the fork"
            else
                git -C "$dir" merge --abort
                problem "\`$path\`: fork patches conflict with COSMIC CE's $ce_pin. Kept $old_pin. Rebase \`$repo\` $branch onto it, or merge it, by hand."
                # The release can still be checked against the fork as it is.
            fi
        fi
    fi
    pin_without[$path]=$(git -C "$dir" rev-parse HEAD)
    pin_with[$path]=${pin_without[$path]}

    # Step 2: System76's release.
    if [[ -n "$rel_pin" ]] && ! contains "$dir" HEAD "$rel_pin"; then
        if git -C "$dir" merge --quiet --no-edit -m "Merge COSMIC $release" "$rel_pin"; then
            echo "   merged System76's $release"
            pin_with[$path]=$(git -C "$dir" rev-parse HEAD)
        else
            git -C "$dir" merge --abort
            block "\`$path\`: conflicts with System76's $release ($rel_pin). Merge that commit into \`$repo\` $branch by hand."
        fi
    elif [[ -n "$rel_pin" && "$release" != "$current_release" ]] && ! contains "$dir" "$old_pin" "$rel_pin"; then
        # Merged by hand ahead of the other components: hold it back until all can move.
        contains "$dir" "$ce_pin" "$rel_pin" || pin_without[$path]=$old_pin
    fi
done

# Components used unchanged from System76 or COSMIC CE.
while read -r key path; do
    name=${key#submodule.}
    name=${name%.path}
    [[ -z "${fork_url[$name]:-}" ]] || continue
    ce_pin=$(pin_at "$ce" "$path")
    [[ -n "$ce_pin" ]] || continue
    old_pin=$(pin_at HEAD "$path")
    rel_pin=$(release_pin "$path")
    pin_without[$path]=$ce_pin
    pin_with[$path]=$ce_pin
    if [[ "${old_pin:-$ce_pin}" == "$ce_pin" && "${rel_pin:-$ce_pin}" == "$ce_pin" ]]; then
        continue
    fi

    url=$(git config --blob "$ce:.gitmodules" "submodule.$name.url")
    dir="$work/$name"
    git init --quiet "$dir"
    fetch_commit "$dir" "$url" "$ce_pin"
    # Keep a newer commit from an earlier release until CE catches up.
    if [[ -n "$old_pin" && "$old_pin" != "$ce_pin" ]] && fetch_commit "$dir" "$url" "$old_pin" &&
        contains "$dir" "$old_pin" "$ce_pin"; then
        pin_without[$path]=$old_pin
        pin_with[$path]=$old_pin
    fi
    [[ -n "$rel_pin" ]] || continue
    rel_url=$(release_url "$path")
    fetch_commit "$dir" "$rel_url" "$rel_pin"
    if contains "$dir" "${pin_without[$path]}" "$rel_pin"; then
        continue
    elif same_repo "$url" "$rel_url"; then
        echo "== $path: System76's $release pins $rel_pin"
        pin_with[$path]=$rel_pin
    else
        block "\`$path\`: COSMIC CE's version lacks System76's $release, and there is no fork of ours to merge them in. Fork $url and point .gitmodules at it."
    fi
done < <(git config --blob "$ce:.gitmodules" --get-regexp '^submodule\..*\.path$')

declare -A new_pin
use_release=0
if [[ -n "$release_tag" ]]; then
    if ((!blocked)) || [[ "$release" == "$current_release" ]]; then
        use_release=1
    else
        problem "Stayed on COSMIC ${current_release:-of COSMIC CE}: no component moves to $release until every conflict above is fixed."
    fi
fi
for path in "${!pin_with[@]}"; do
    if ((use_release)); then new_pin[$path]=${pin_with[$path]}; else new_pin[$path]=${pin_without[$path]}; fi
done

if [[ "$PUSH" == 1 ]]; then
    for name in "${fork_names[@]}"; do
        path=${fork_path[$name]}
        head=${fork_head[$name]:-}
        pin=${new_pin[$path]}
        # Nothing to push when the fork already has the commit.
        [[ -n "$head" ]] && ! contains "$work/$name" "$head" "$pin" || continue
        branch=${fork_branch[$name]}
        if ! git -C "$work/$name" push --quiet --force-with-lease="$branch:$head" origin "$pin:refs/heads/$branch"; then
            # Pinning a commit that is not on GitHub would break every checkout.
            problem "\`$path\`: could not push to ${fork_url[$name]}. Is the repository in SYNC_TOKEN's list? Nothing was merged."
            exit 1
        fi
    done
fi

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
    # Write only real changes: git config also rewrites the indentation of the line.
    if [[ "$(git config -f .gitmodules "submodule.$name.url" || true)" != "${fork_url[$name]}" ]]; then
        git config -f .gitmodules "submodule.$name.url" "${fork_url[$name]}"
    fi
    branch=${fork_has_branch[$name]}
    if [[ -n "$branch" && "$(git config -f .gitmodules "submodule.$name.branch" || true)" != "$branch" ]]; then
        git config -f .gitmodules "submodule.$name.branch" "$branch"
    fi
done
for path in "${!new_pin[@]}"; do
    git update-index --add --cacheinfo "160000,${new_pin[$path]},$path"
done
if ((use_release)) && [[ "$release" != "$current_release" ]]; then
    mkdir -p "$(dirname "$RELEASE_FILE")"
    printf '%s\n' "$release" > "$RELEASE_FILE"
    git add "$RELEASE_FILE"
fi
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
    if ((use_release)) && [[ "$release" != "$current_release" ]]; then
        git commit --quiet -m "Update to COSMIC $release"
    else
        git commit --quiet -m "Pin updated components"
    fi
else
    echo "Nothing to commit."
fi

if [[ "$PUSH" == 1 ]]; then
    git push --quiet origin HEAD
fi

[[ ! -s "$PROBLEMS_FILE" ]]
