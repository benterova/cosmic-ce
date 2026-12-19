#!/usr/bin/env bash
# Run the unit tests of one forked component. Used by .github/workflows/test.yml
# (inside a Fedora container with the component's build dependencies) and works
# locally too: scripts/component-tests.sh cosmic-comp
#
# Tests that need a display, a GPU or fingerprint hardware are not run here.
set -euo pipefail

component=${1:?usage: scripts/component-tests.sh <component>}
cd "$(dirname "$0")/../$component"

case "$component" in
    cosmic-settings-daemon) cargo test --locked --bin cosmic-settings-daemon ;;
    cosmic-comp | cosmic-settings) cargo test --locked --workspace ;;
    *) cargo test --locked ;;
esac
