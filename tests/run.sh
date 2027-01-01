#!/usr/bin/env bash
# Render the fixtures and check the `enabled` switch of the animate shortcode,
# and the text that a call without animation keeps.
# Run from any directory: bash tests/run.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
rsync -a --delete ../_extensions/ _extensions/
log=$(mktemp)
trap 'rm -f "${log}"' EXIT
quarto render . >"${log}" 2>&1 || {
  cat "${log}" >&2
  exit 1
}

failures=0
check_line() {
  local file=$1 expected=$2
  if grep -qxF -- "${expected}" "${file}"; then
    echo "ok   ${file}: ${expected}"
  else
    echo "FAIL ${file}: missing line: ${expected}" >&2
    failures=$((failures + 1))
  fi
}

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
check empty-result 0
check unknown-effect 0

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

# shellcheck disable=SC2016 # The dollar signs are literal text of the output.
{
  check_line _site/disabled-block.html '<p>Hello</p>'
  check_line _site/disabled-block.html '<p>Say "hi" to #1 for $5 in a_b &amp; 100%</p>'
  check_line _site/disabled-block.md 'Hello'
  check_line _site/disabled-block.md 'Say "hi" to #1 for \$5 in a_b & 100%'
  check_line _site/disabled-inline.html '<p>Before Hello after.</p>'
  check_line _site/disabled-inline.html '<p>Special Say "hi" to #1 for $5 in a_b &amp; 100% done.</p>'
  check_line _site/disabled-inline.html '<p>Nothing here.</p>'
  check_line _site/disabled-inline.md 'Before Hello after.'
  check_line _site/disabled-inline.md 'Special Say "hi" to #1 for \$5 in a_b & 100% done.'
  check_line _site/disabled-inline.md 'Nothing here.'
}

# A switched off page loads nothing of the extension.
for file in disabled-block disabled-inline; do
  if grep -qE 'animate__|animate\.min\.css' "_site/${file}.html"; then
    echo "FAIL ${file}: animation class or stylesheet in the page" >&2
    failures=$((failures + 1))
  fi
done

check_line _site/unknown-effect.html '<p>Alone a &lt; b &amp; c</p>'
check_line _site/unknown-effect.html '<p>Before kept text after.</p>'
if grep -q 'Unknown animation "unknown"' "${log}"; then
  echo "ok   warning for the unknown effect"
else
  echo "FAIL no warning for the unknown effect" >&2
  failures=$((failures + 1))
fi

# The option accepts `infinite`, as the shortcode attribute does.
if grep -q 'animate__infinite' _site/repeat-infinite.html && ! grep -q 'repeat: must be' "${log}"; then
  echo "ok   infinite repeat as an option"
else
  echo "FAIL infinite repeat as an option: class missing, or warning from the schema" >&2
  failures=$((failures + 1))
fi

# A format without JavaScript prints the text of the call, and keeps the spaces around it.
# Each writer escapes special characters in its own way.
for file in _site/non-html.md _site/non-html.typ _site/non-html.tex; do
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
  check_line _site/non-html.typ 'Special Say \"hi\" to \#1 for \$5 in a\_b & 100% done.'
  check_line _site/non-html.tex 'Special Say "hi" to \#1 for \$5 in a\_b \& 100\% done.'
}

exit "${failures}"
