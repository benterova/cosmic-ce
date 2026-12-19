# benterova/cosmic-ce

A personal fork of [COSMIC CE](https://github.com/krakotay/cosmic-ce), built as a Fedora Atomic image.

## Changes on top of COSMIC CE

- **Compositor** supports the `wlr-gamma-control-unstable-v1` protocol, so night light tools such as `wlsunset` and `gammastep` can warm the display. Gamma ramps survive modesets and VT switches and reset when the client exits.
- **Night light** in Settings → Displays: on/off, warmth (1000–6500 K) and a schedule (sunset to sunrise, custom hours or always on). cosmic-settings-daemon applies it through the compositor's gamma control, with a 2 s fade.
- **Fingerprint**:
  - The lock screen accepts a fingerprint or a password at the same time, whichever comes first.
  - Polkit pop-ups (including `pkexec`) show fingerprint prompts clearly; the password field opens after a failed scan.
  - Settings → System → Users enrolls and removes fingerprints.
  - The login screen at boot and after logout is password-only, so the keyring unlocks.
- **Fedora Atomic image** layers the COSMIC CE RPMs over Fedora COSMIC Atomic 45 and publishes `ghcr.io/benterova/cosmic-ce-atomic`. It rebuilds daily to pick up Fedora base updates.
- **Daily sync** with COSMIC CE `master`: component forks are rebased onto CE's pins and CE is merged. Conflicts open a "Sync with COSMIC CE" issue.

Keep fork changes listed here rather than in `CHANGELOG.md`, which tracks COSMIC CE and would conflict on every sync.

## Install

```bash
rpm-ostree rebase ostree-unverified-registry:ghcr.io/benterova/cosmic-ce-atomic:latest
```

## Building locally

`scripts/dev.sh <component> [cargo args]` builds with sccache and mold into one shared `target/`, at low CPU and I/O priority, with 8 jobs and a 24G soft memory cap (`DEV_JOBS`, `DEV_MEMORY_HIGH` to change). Default is `build --release`; for tests: `scripts/dev.sh cosmic-comp test --locked`.

## Tests

- `scripts/component-tests.sh <component>`: unit tests of a forked component.
- `scripts/test-sync-ce.sh`: sync scenarios against throwaway repos.
- `scripts/check-image.sh`: run inside the built image; confirms the fork's packages, PAM files and features are present.

The Atomic image workflow runs all three; a failure publishes no image and keeps the previous RPM set.

## Build flags

RPMs build with cross-crate Thin LTO for every component and `-Ctarget-cpu=x86-64-v3` (AVX2; Intel Haswell / AMD Excavator, 2015, or newer), on top of Fedora's `-Copt-level=3 -Ccodegen-units=1`. The image does not run on older CPUs. To build for any x86-64 CPU, set the `RPM_TARGET_CPU` variable to `x86-64` in the package build.

## Stored RPMs

The `fedora-rpms` release holds the latest tested RPM set; the image workflow replaces its files in place. If the release is ever deleted, recreate it once with any RPM set (`gh release create fedora-rpms --prerelease --target <full sha> *.rpm`).

## Component forks

Submodules whose URL points at `github.com/benterova/` carry fork patches on their `master` branch. The sync rebases those patches onto the commit COSMIC CE pins.
