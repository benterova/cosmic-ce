#!/usr/bin/env bash
# Build or test a COSMIC component locally without taking over the machine.
#
#   scripts/dev.sh <component> [cargo args...]     default args: build --release
#   scripts/dev.sh cosmic-comp test --locked
#   scripts/dev.sh cosmic-settings build --release -p cosmic-settings
#
# - sccache caches compiled crates across components and rebuilds.
# - mold links (much faster than ld for these binaries).
# - All components share one target directory, so common crates build once. It lives
#   in ~/.cache/build, a separate btrfs subvolume when possible, so snapper
#   snapshots of /home never capture build output.
# - Runs at low CPU and I/O priority with a capped job count, and inside a
#   systemd user scope with a soft memory limit when systemd is available.
#
# Tunables (environment): DEV_JOBS (default 8), DEV_MEMORY_HIGH (default 24G),
# DEV_TARGET_DIR (default ~/.cache/build/cosmic-ce/target).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
component=${1:?usage: scripts/dev.sh <component> [cargo args...]}
shift
args=("$@")
((${#args[@]})) || args=(build --release)

dir="$root/$component"
[[ -f "$dir/Cargo.toml" ]] || { echo "No Cargo.toml in $dir" >&2; exit 1; }

for tool in sccache mold; do
    command -v "$tool" >/dev/null || { echo "Install $tool first (e.g. pacman -S $tool / dnf install $tool)." >&2; exit 1; }
done

export RUSTC_WRAPPER=sccache
export CARGO_BUILD_JOBS=${DEV_JOBS:-8}
build_root=${XDG_CACHE_HOME:-$HOME/.cache}/build
if [[ ! -d "$build_root" ]]; then
    # A nested subvolume is excluded from snapshots of its parent subvolume.
    btrfs subvolume create "$build_root" >/dev/null 2>&1 || mkdir -p "$build_root"
fi
export CARGO_TARGET_DIR=${DEV_TARGET_DIR:-$build_root/cosmic-ce/target}
export CARGO_INCREMENTAL=0 # sccache cannot cache incremental builds
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-fuse-ld=mold"

cmd=(nice -n 15 ionice -c 3 cargo "${args[@]}")
if command -v systemd-run >/dev/null && systemctl --user show-environment >/dev/null 2>&1; then
    cmd=(systemd-run --user --scope --quiet --collect
        -p "MemoryHigh=${DEV_MEMORY_HIGH:-24G}" -p CPUWeight=20 -p IOWeight=20
        "${cmd[@]}")
fi

echo "[$component] ${args[*]} (jobs $CARGO_BUILD_JOBS, target $CARGO_TARGET_DIR)"
cd "$dir"
"${cmd[@]}"
sccache --show-stats 2>/dev/null | grep -E '^(Compile requests|Cache hits|Cache misses) ' || true
