#!/usr/bin/env bash
# Checks run inside the built Atomic image (podman run ... bash /check/check-image.sh).
# They confirm the fork's pieces are installed, not just that the image builds.
set -uo pipefail

failures=0
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then echo "ok   $name"; else echo "FAIL $name"; failures=$((failures + 1)); fi; }

for pkg in cosmic-comp cosmic-settings cosmic-settings-daemon cosmic-greeter cosmic-osd cosmic-session; do
    check "$pkg is a COSMIC CE build" bash -c "rpm -q --qf '%{RELEASE}' $pkg | grep -q cosmicce"
done

check "compositor offers gamma control (night light)" \
    grep -qa zwlr_gamma_control_manager_v1 /usr/bin/cosmic-comp
check "settings daemon drives gamma control" \
    grep -qa zwlr_gamma_control_manager_v1 /usr/bin/cosmic-settings-daemon
check "settings has the night light config" \
    grep -qa com.system76.CosmicSettings.NightLight /usr/bin/cosmic-settings
check "settings talks to fprintd" grep -qa net.reactivated.Fprint /usr/bin/cosmic-settings
check "lock screen talks to fprintd" grep -qa net.reactivated.Fprint /usr/bin/cosmic-greeter

check "lock screen password stack installed" test -f /usr/lib/pam.d/cosmic-greeter-password
check "lock screen password stack has no fingerprint" \
    bash -c '! grep -v "^[[:space:]]*#" /usr/lib/pam.d/cosmic-greeter-password | grep -q pam_fprintd && grep -q "substack *password-auth" /usr/lib/pam.d/cosmic-greeter-password'
check "login screen is password-only" grep -Eq '^auth +substack +password-auth' /usr/lib/pam.d/greetd
check "fingerprint-auth stack exists" test -e /etc/pam.d/fingerprint-auth -o -e /usr/lib/pam.d/fingerprint-auth
check "fprintd installed" rpm -q fprintd fprintd-pam

if ((failures)); then
    echo "$failures image check(s) failed."
    exit 1
fi
echo "All image checks passed."
