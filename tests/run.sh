#!/usr/bin/env bash
# Render the fixtures and check the `enabled` switch of the animate shortcode,
# and the text that a call without animation keeps.
# Run from any directory: bash tests/run.sh
# Set QUARTO to check another engine: QUARTO=/path/to/q2 bash tests/run.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
rsync -a --delete ../_extensions/ _extensions/
log=$(mktemp)
trap 'rm -f "${log}"' EXIT
render() {
  "${QUARTO:-quarto}" render "$@" >>"${log}" 2>&1 || {
    cat "${log}" >&2
    exit 1
  }
}

render .
# Quarto 2 renders only the first format of a document, so ask for each other one.
render disabled-block.qmd --to gfm
render disabled-inline.qmd --to gfm
render non-html.qmd --to latex
render non-html.qmd --to typst

failures=0
check_line() {
  local file=$1 expected=$2
  # Quarto 2 writes `&quot;` for a quote in HTML, and keeps both spaces around an empty call.
  if sed -e 's/&quot;/"/g' -e 's/  */ /g' "${file}" | grep -xF -- "${expected}" >/dev/null; then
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
warning='Unknown animation "unknown"'
# Quarto 2 prints the first warning of a shortcode call again in place of the second,
# so only the schema warning shows there (2.0.56 and 2.0.57 nightly).
version=$("${QUARTO:-quarto}" --version)
if [[ ${version} == q2* ]]; then
  warning='got unknown\.'
fi
if grep -q "${warning}" "${log}"; then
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

# The timing variables of the first call reach the page once, after the
# stylesheet that sets their defaults.
check_variables() {
  local file=$1 style=$2 count css_line style_line
  count=$(grep -c -- '<style>:root{--animate-duration:' "_site/${file}.html" || true)
  css_line=$(grep -n 'animate\.min\.css' "_site/${file}.html" | head -n 1 | cut -d: -f1 || true)
  style_line=$(grep -nF -- "${style}" "_site/${file}.html" | head -n 1 | cut -d: -f1 || true)
  if [ "${count}" = 1 ] && [ -n "${css_line}" ] && [ -n "${style_line}" ] && [ "${style_line}" -gt "${css_line}" ]; then
    echo "ok   ${file}: ${style}"
  else
    echo "FAIL ${file}: expected one ${style} after the stylesheet, found ${count} block(s)" >&2
    failures=$((failures + 1))
  fi
}

check_variables variables-page '<style>:root{--animate-duration:4s;--animate-delay:1s;--animate-repeat:2}</style>'
check_variables variables-deck '<style>:root{--animate-duration:3s;--animate-delay:1s;--animate-repeat:2}</style>'

exit "${failures}"
