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

## Component forks

Submodules whose URL points at `github.com/benterova/` carry fork patches on their `master` branch. The sync rebases those patches onto the commit COSMIC CE pins.
