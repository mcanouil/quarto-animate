# shellcheck shell=bash
# Shared functions of the check hooks.
#
# A check hook is a script that quarto-extension-test runs after the assertions
# of a document pass. It reads the render from the EXTENSION_TEST_* variables,
# prints one TAP line for each check on standard output, and exits non-zero when
# a check failed. The working directory is the tests directory.
#
# Source this file from a hook, after `set -euo pipefail`.
#
# Requires, only for the functions that use them: `quarto call axe` (Quarto
# 1.11.4 or later), `quarto install verapdf`, python3, pdftotext from poppler,
# node, and a Chromium-based browser.
#
# @license MIT
# @copyright 2026 Mickaël Canouil
# @author Mickaël Canouil

# The format name without the extension prefix: html, revealjs or typst.
format="${EXTENSION_TEST_FORMAT:-}"
format="${format##*-}"
# shellcheck disable=SC2034 # the hooks that source this file read it
output="${EXTENSION_TEST_OUTPUT:-}"

tap_n=0
tap_failed=0

# Report a passing check.
# $1 name.
tap_ok() {
	tap_n=$((tap_n + 1))
	printf 'ok %d - %s\n' "${tap_n}" "$1"
}

# Report a failing check, and what it expected.
# $1 name. $2 what the check expected.
tap_not_ok() {
	tap_n=$((tap_n + 1))
	tap_failed=$((tap_failed + 1))
	printf 'not ok %d - %s\n' "${tap_n}" "$1"
	printf '# expected %s\n' "$2"
}

# Run a command, and report its outcome as one check.
# $1 name. $2 what the check expects. The rest is the command.
expect() {
	local name="$1" what="$2"
	shift 2
	if "$@"; then
		tap_ok "${name}"
	else
		tap_not_ok "${name}" "${what}"
	fi
}

# Print the plan, and answer whether every check passed.
tap_done() {
	printf '1..%d\n' "${tap_n}"
	[ "${tap_failed}" -eq 0 ]
}

# Stop the hook with a TAP bail-out: a hook that cannot run must not pass.
# $1 reason.
bail() {
	printf 'Bail out! %s\n' "$1"
	exit 1
}

# Stop with the skip code, for a format that the hook does not check.
# $1 hook name.
skip_format() {
	printf '# %s does not apply to the %s format\n' "$1" "${format}"
	exit 77
}

# Stop when a command is missing.
# $1 command.
need() {
	command -v "$1" >/dev/null 2>&1 || bail "$1 is not installed"
}

# Succeed when a file holds a fixed string.
# $1 file. $2 string.
has() {
	grep -qF -- "$2" "$1"
}

# Succeed when a file lacks a fixed string.
# $1 file. $2 string.
lacks() {
	! grep -qF -- "$2" "$1"
}

# Answer the text of a PDF, with the layout kept.
# Status 141 is SIGPIPE: the reader of a pipe, such as `grep -q`, stopped
# reading after its match, which is not a failure of pdftotext.
# $1 PDF file.
pdf_text() {
	pdftotext -layout "$1" - || [ $? -eq 141 ]
}

# Set verapdf_bin to the veraPDF command line: VERAPDF, then the copy that
# Quarto installs on macOS and on Linux. A hook that cannot find it stops.
find_verapdf() {
	local candidate
	for candidate in "${VERAPDF:-}" \
		"${HOME}/Library/Application Support/quarto/verapdf/verapdf" \
		"${XDG_DATA_HOME:-${HOME}/.local/share}/quarto/verapdf/verapdf"; do
		if [ -n "${candidate}" ] && [ -x "${candidate}" ]; then
			verapdf_bin="${candidate}"
			return 0
		fi
	done
	bail 'veraPDF is not installed; run "quarto install verapdf", or set VERAPDF to its command line.'
}

# Succeed when the PDF complies with the PDF/UA-1 profile of veraPDF.
# Needs find_verapdf first.
# $1 PDF file.
verapdf_ua1() {
	local report
	report="$("${verapdf_bin}" --flavour ua1 "$1")"
	grep -q '<validationReport ' <<<"${report}" && grep -q 'isCompliant="true"' <<<"${report}"
}

# Answer the alternative texts of a PDF, one per line, from the /Alt entries of
# its objects (inflating the compressed streams that hold them).
# $1 PDF file.
pdf_alt_texts() {
	python3 -I - "$1" <<'PY'
import re
import sys
import zlib

data = open(sys.argv[1], "rb").read()
chunks = [data]
for match in re.finditer(rb"(?<!end)stream\r?\n", data):
    end = data.find(b"endstream", match.end())
    try:
        chunks.append(zlib.decompress(data[match.end():end]))
    except zlib.error:
        continue
for chunk in chunks:
    for literal in re.findall(rb"/Alt\s*\(((?:[^()\\]|\\.)*)\)", chunk):
        print(literal.decode("latin-1"))
    for hexed in re.findall(rb"/Alt\s*<([0-9A-Fa-f\s]*)>", chunk):
        raw = bytes.fromhex(re.sub(rb"\s", b"", hexed).decode())
        print(raw[2:].decode("utf-16-be") if raw[:2] == b"\xfe\xff" else raw.decode("latin-1"))
PY
}

# Set browser_bin to a Chromium-based browser: CHROME_PATH, QUARTO_CHROMIUM,
# an installed Brave, Chrome or Chromium, then the newest Chromium that
# Playwright downloaded (macOS and Linux caches). A hook that cannot find one
# stops.
find_browser() {
	local candidate
	for candidate in "${CHROME_PATH:-}" "${QUARTO_CHROMIUM:-}" \
		"/Applications/Brave Browser.app/Contents/MacOS/Brave Browser" \
		"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
		"/Applications/Chromium.app/Contents/MacOS/Chromium" \
		"$(command -v google-chrome || true)" "$(command -v chromium || true)" \
		"$(command -v chromium-browser || true)" "$(command -v brave-browser || true)" \
		"$(find "${HOME}/Library/Caches/ms-playwright" "${HOME}/.cache/ms-playwright" -maxdepth 6 -type f \
			\( -path '*/chromium-*/Contents/MacOS/*' -o -path '*/chromium-*/chrome-linux*/chrome' \) 2>/dev/null | sort -V | tail -n 1)"; do
		if [ -n "${candidate}" ] && [ -x "${candidate}" ]; then
			# shellcheck disable=SC2034 # the hooks that source this file read it
			browser_bin="${candidate}"
			return 0
		fi
	done
	bail 'no Chromium-based browser found; set CHROME_PATH to one.'
}

# Run quarto call axe, and answer its exit status. If the scan fails, print the
# start of its report. quarto call axe writes no report when the scan stops
# before the end, for example when Chrome does not start, and its --quiet flag
# hides the error line that gives the cause. So the output goes to a log file,
# and the end of that log is printed when there is no report.
# $1 report file, in a directory that the caller removes. The rest are the
# arguments of quarto call axe.
axe_scan() {
	local report="$1" log status=0
	shift
	log="$(dirname "${report}")/scan.log"
	quarto call axe "$@" --fail-on minor --report "${report}" >"${log}" 2>&1 || status=$?
	if [ "${status}" -ne 0 ]; then
		if [ -f "${report}" ]; then
			sed 's/^/# /' "${report}" | head -n 40
		else
			printf '# quarto call axe exited %s and wrote no report:\n' "${status}"
			tail -n 20 "${log}" | sed -e $'s/\033\\[[0-9;]*m//g' -e 's/^/# /'
		fi
	fi
	return "${status}"
}

# Succeed when axe-core finds nothing on the HTML output, in each colour scheme
# that the page has, at 1440 and 320 pixels wide (the default matrix of quarto
# call axe), other than the findings that _axe-baseline.json accepts. The scan
# reads the baseline and writes its artefacts to _axe-checks at the root of the
# tests project.
axe_clean() {
	local scratch status=0
	scratch="$(mktemp -d)"
	axe_scan "${scratch}/report.md" "$(dirname "${output}")" --pages "$(basename "${output}")" --settle 500 || status=$?
	# Asked only after a scan with no report, so a passing page starts Quarto once.
	if [ "${status}" -ne 0 ] && [ ! -f "${scratch}/report.md" ] && ! quarto call axe --help >/dev/null 2>&1; then
		rm -rf "${scratch}"
		bail 'this Quarto has no "quarto call axe"; use Quarto 1.11.4 or later.'
	fi
	rm -rf "${scratch}"
	return "${status}"
}

# Run a probe script on a copy of a Reveal.js deck in a headless browser, and
# print the text that it writes. The probe reads the slide ids from
# window.DECK_PROBE_SLIDES, and writes its result in <pre id="deck-probe">.
# PROBE_QUERY adds a query to the address, for example "?print-pdf".
# PROBE_WINDOW sets the window size, "1600,900" by default.
# Prints nothing when the probe writes nothing before the timeout of
# deck-probe-run.mjs. Needs node, and find_browser first.
# $1 deck HTML file. $2 probe script. The rest are slide ids.
probe_slides() {
	local probe="${1%.html}-probe.html"
	python3 -I - "$1" "${probe}" "${@:2}" <<'PY'
import json
import sys

source, probe, script = sys.argv[1:4]
with open(script, encoding="utf-8") as handle:
    code = handle.read()
inject = "<script>window.DECK_PROBE_SLIDES = %s;</script><script>%s</script>" % (json.dumps(sys.argv[4:]), code)
with open(source, encoding="utf-8") as handle:
    html = handle.read()
# The last closing tag ends the page. An earlier one can be text in a script.
head, tag, tail = html.rpartition("</body>")
with open(probe, "w", encoding="utf-8") as handle:
    handle.write(head + inject + tag + tail)
PY
	node "$(dirname "${BASH_SOURCE[0]}")/deck-probe-run.mjs" "${browser_bin}" "${probe}" "${PROBE_QUERY:-}" || true
	rm -f "${probe}"
}
