#!/usr/bin/env bash
# shellcheck disable=SC2154 # format is set by lib.sh
set -euo pipefail

# Check hook: axe-core finds no violation on an HTML page, other than the
# findings that _axe-baseline.json accepts.
#
# Exits 77 for a format other than HTML.
#
# @license MIT
# @copyright 2026 Mickaël Canouil
# @author Mickaël Canouil

# shellcheck source=/dev/null # lib.sh is checked on its own
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ "${format}" = html ] || skip_format axe.sh

expect "html-axe" "no axe-core finding in light and dark, at 1440 and 320 pixels" axe_clean
tap_done
