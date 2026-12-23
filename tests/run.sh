#!/usr/bin/env bash
# Render the fixtures and check the `enabled` switch of the animate shortcode.
# Run from any directory: bash tests/run.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
rsync -a --delete ../_extensions/ _extensions/
quarto render . --quiet

failures=0
check() {
  local file=$1 expected=$2 count
  count=$(grep -c 'animate__animated animate__bounce' "_site/${file}.html" || true)
  if [ "${count}" != "${expected}" ]; then
    echo "FAIL ${file}: expected ${expected} animated span(s), found ${count}" >&2
    failures=$((failures + 1))
  else
    echo "ok   ${file}"
  fi
}

check enabled-block 1
check enabled-inline 1
check disabled-block 0
check disabled-inline 0
check empty-result 0

# A disabled call, or one with an empty result, leaves no placeholder and no empty paragraph.
for file in disabled-block disabled-inline empty-result; do
  if grep -q '?animate' "_site/${file}.html"; then
    echo "FAIL ${file}: placeholder left behind" >&2
    failures=$((failures + 1))
  fi
  if grep -q '<p></p>' "_site/${file}.html"; then
    echo "FAIL ${file}: empty paragraph left behind" >&2
    failures=$((failures + 1))
  fi
done

exit "${failures}"
