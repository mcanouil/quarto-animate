#!/usr/bin/env bash
# Render the fixtures and check the `enabled` switch of the animate shortcode,
# and the text that formats without JavaScript keep.
# Run from any directory: bash tests/run.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
rsync -a --delete ../_extensions/ _extensions/
# `keep-typ` writes next to the source, so remove the last one before the render.
rm -f non-html.typ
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

# A format without JavaScript prints the text of the call, and keeps the spaces around it.
# Each writer escapes special characters in its own way.
check_line() {
  local file=$1 expected=$2
  if grep -qxF -- "${expected}" "${file}"; then
    echo "ok   ${file}: ${expected}"
  else
    echo "FAIL ${file}: missing line: ${expected}" >&2
    failures=$((failures + 1))
  fi
}

for file in _site/non-html.md non-html.typ _site/non-html.tex; do
  check_line "${file}" 'Alone in its own paragraph'
  check_line "${file}" 'Before several words here after.'
  check_line "${file}" 'Glued(no spaces)end.'
  check_line "${file}" 'Exit leaving text done.'
  check_line "${file}" 'Unknown kept text done.'
  check_line "${file}" 'Nothing here.'
done
# shellcheck disable=SC2016 # The dollar signs are literal text of the output.
{
  check_line _site/non-html.md 'Special Say "hi" to #1 for \$5 in a_b & 100% done.'
  check_line non-html.typ 'Special Say \"hi\" to \#1 for \$5 in a\_b & 100% done.'
  check_line _site/non-html.tex 'Special Say "hi" to \#1 for \$5 in a\_b \& 100\% done.'
}

exit "${failures}"
