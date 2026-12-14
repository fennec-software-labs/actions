#!/bin/sh
# Shared CI checks, the same on a laptop and on GitHub. A repo lists its
# parts in ci-parts.sh at its root; this runs them. Run it before every
# push (make ci, or a pre-push hook) so CI on GitHub runs once and passes.
#
#   ci-local.sh                 what changed since origin/main, and security
#   ALL=1 ci-local.sh           every part
#   ci-local.sh --part NAME     one part's commands only (CI's part jobs)
#   ci-local.sh --changed BASE  which parts BASE..HEAD touches, as JSON (CI)
#
# ci-parts.sh, plain sh:
#
#   parts="app"                         the parts, in the order they run
#   app_paths='^src/|^package\.json$'  files that make it run (extended regex)
#   app_when() { [ -f package.json ]; } optional: run only when this holds
#   app() { npm ci && npm test; }       its commands, from the repo root
#
# A change under .github/workflows/ or to ci-parts.sh runs every part.
# Security here mirrors this repo's security action (keep them in step):
# gitleaks on the new commits and uncommitted files, osv-scanner, and
# actionlint and zizmor when .github changed. Tools come from this repo's
# pinned, checksummed installer, cached in ~/.cache/fennec-ci.
set -eu

engine_dir=$(cd "$(dirname "$0")" && pwd)
root=$(git rev-parse --show-toplevel)
cd "$root"
cache=${XDG_CACHE_HOME:-$HOME/.cache}/fennec-ci
mkdir -p "$cache"

say() { printf '\n== %s\n' "$*" >&2; }
fail() { printf '\nci: FAILED: %s\n' "$*" >&2; exit 1; }

parts_file=${CI_PARTS:-ci-parts.sh}
parts=""
[ -f "$parts_file" ] || fail "no $parts_file at the repo root (see fennec-software-labs/actions README)"
# shellcheck disable=SC1090
. "./$parts_file"

# The files a change touches; "ALL" for everything.
changed_files() { # base
	if [ "${ALL:-}" = 1 ] || [ -z "$1" ] || ! git cat-file -e "$1^{commit}" 2>/dev/null; then
		echo ALL
		return
	fi
	if [ "${2:-}" = local ]; then
		(git diff --name-only "$1"; git ls-files --others --exclude-standard) | sort -u
	else
		git diff --name-only "$1" HEAD
	fi
}
has() { [ "$files" = ALL ] || printf '%s\n' "$files" | grep -qE "$1"; }
everything='^\.github/workflows/|^ci-parts\.sh$'
wanted() { # part
	eval "pat=\${$1_paths:-}"
	if command -v "$1_when" > /dev/null 2>&1 && ! "$1_when"; then return 1; fi
	[ -z "$pat" ] && return 1
	has "$everything|$pat"
}

# --- CI: which parts changed --------------------------------------------
if [ "${1:-}" = --changed ]; then
	files=$(changed_files "${2:-}")
	json="{"
	sep=""
	for p in $parts; do
		v=false
		wanted "$p" && v=true
		json="$json$sep\"$p\":$v"
		sep=","
	done
	printf '%s}\n' "$json"
	exit 0
fi

# --- one part ------------------------------------------------------------
run_part() {
	say "$1"
	command -v "$1" > /dev/null 2>&1 || fail "$parts_file has no function $1"
	# Its own subshell with set -e in force. Written as ( "$1" ) || fail,
	# the shell ignores set -e inside the part, so only its last command
	# would count: a failing test followed by a passing check passed.
	set +e
	(
		set -e
		"$1"
	)
	rc=$?
	set -e
	[ "$rc" -eq 0 ] || fail "$1 (exit $rc)"
}
if [ "${1:-}" = --part ]; then
	[ -n "${2:-}" ] || fail "--part needs a part's name"
	run_part "$2"
	exit 0
fi

# --- on a laptop: what changed, security, then the parts ---------------
git fetch -q origin main 2> /dev/null || true
base=$(git merge-base origin/main HEAD 2> /dev/null || echo "")
files=$(changed_files "$base" local)
run=""
for p in $parts; do
	wanted "$p" && run="$run $p"
done
say "changed since origin/main: ${run:- no parts}"

actions_raw="https://raw.githubusercontent.com/fennec-software-labs/actions/v1"

tools() {
	installer=$engine_dir/../tools/install.sh
	if [ ! -f "$installer" ]; then
		curl -fsSL --retry 3 "$actions_raw/tools/install.sh" > "$cache/install.sh.new"
		if ! cmp -s "$cache/install.sh.new" "$cache/install.sh" 2> /dev/null; then
			rm -rf "$cache/ci-tools"
			mv "$cache/install.sh.new" "$cache/install.sh"
		else
			rm "$cache/install.sh.new"
		fi
		installer=$cache/install.sh
	fi
	for t in "$@"; do
		[ -x "$cache/ci-tools/$t" ] || RUNNER_TEMP=$cache GITHUB_PATH=/dev/null sh "$installer" "$t" > /dev/null
	done
	PATH=$cache/ci-tools:$PATH
}

say security
tools gitleaks osv-scanner actionlint
if [ -n "$base" ] && [ "$(git rev-list --count "$base..HEAD")" -gt 0 ]; then
	gitleaks git --no-banner --redact -v --log-opts="$base..HEAD" . || fail "gitleaks: a secret in the new commits"
fi
for f in $( (git diff --name-only HEAD; git ls-files --others --exclude-standard) | sort -u); do
	[ -f "$f" ] || continue
	# Quiet first; on a finding, again with -v to show it (redacted).
	gitleaks dir --no-banner --redact "$f" > /dev/null 2>&1 || {
		gitleaks dir --no-banner --redact -v "$f" || true
		fail "gitleaks: a secret in $f"
	}
done
osv-scanner scan source --no-call-analysis=go -r . > "$cache/osv.txt" 2>&1 || {
	# 128: no lockfile found, nothing to check.
	[ $? -eq 128 ] || { cat "$cache/osv.txt"; fail "osv-scanner: a known vulnerability"; }
}
if has '^\.github/' && [ -d .github/workflows ]; then
	actionlint || fail actionlint
	sec_action=$engine_dir/../security/action.yml
	if [ -f "$sec_action" ]; then
		zv=$(grep -o 'zizmor==[0-9.]*' "$sec_action" | head -1)
	else
		zv=$(curl -fsSL --retry 3 "$actions_raw/security/action.yml" | grep -o 'zizmor==[0-9.]*' | head -1)
	fi
	[ -n "$zv" ] || fail "couldn't read the zizmor version"
	if ! { [ -x "$cache/zizmor-venv/bin/zizmor" ] && "$cache/zizmor-venv/bin/zizmor" --version | grep -q "${zv#zizmor==}"; }; then
		python3 -m venv "$cache/zizmor-venv" && "$cache/zizmor-venv/bin/pip" -q install "$zv"
	fi
	config=""
	[ -f .github/zizmor.yml ] && config="--config .github/zizmor.yml"
	# shellcheck disable=SC2086
	"$cache/zizmor-venv/bin/zizmor" --offline $config .github || fail zizmor
fi

for p in $run; do
	run_part "$p"
done
printf '\nci: passed. Push once; CI on GitHub should pass too.\n' >&2
