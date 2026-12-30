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
#
# Runs at the same time (several worktrees) share that cache, so a run
# writes only to a folder of its own, run-*, removed when it ends. A
# finished tool is moved to tool-<name>-<version>, which no run changes.
# Tool folders unused for CI_CACHE_DAYS days (30) are deleted, by a run
# that has the cache to itself.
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

# Every run holds a shared lock on the cache until it ends. Only a run that
# gets it alone cleans up: no other run is using a tool folder then, and any
# run-* folder is left from a run that was killed. Runs never wait for each
# other, only for a cleanup. Without flock, or on a disk that can't lock,
# nothing is cleaned up.
if command -v flock > /dev/null 2>&1; then
	exec 9> "$cache/lock"
	if flock -n -x 9 2> /dev/null; then
		rm -rf "$cache"/run-*
		find "$cache" -maxdepth 1 -type d -name 'tool-*' \
			-mtime "+${CI_CACHE_DAYS:-30}" -exec rm -rf {} + || true
	fi
	flock -s 9 2> /dev/null || true
fi
run_dir=$(mktemp -d "$cache/run-XXXXXX")
trap 'rm -rf "$run_dir"' EXIT
# sh doesn't run the EXIT trap when a signal ends it, unless it exits here.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

actions_raw="https://raw.githubusercontent.com/fennec-software-labs/actions/v1"

# Puts a cached tool on the PATH, if it's there. The touch marks it as used.
cached() { # name version
	touch -c "$cache/tool-$1-$2"
	[ -x "$cache/tool-$1-$2/$1" ] || return 1
	PATH=$cache/tool-$1-$2:$PATH
}
# Moves a finished tool's folder into the cache in one step. When another
# run got there first the move fails, and that run's copy is as good.
keep() { # name version folder
	mv -fT "$3" "$cache/tool-$1-$2" 2> /dev/null || true
	cached "$1" "$2" || fail "couldn't install $1 in $cache/tool-$1-$2"
}

tools() {
	installer=$engine_dir/../tools/install.sh
	if [ ! -f "$installer" ]; then
		installer=$run_dir/install.sh
		[ -f "$installer" ] || curl -fsSL --retry 3 "$actions_raw/tools/install.sh" > "$installer" ||
			fail "couldn't download the tools installer"
	fi
	# The installer holds the versions, so its hash stands for them.
	iv=$(sha256sum < "$installer" | cut -c1-16)
	for t in "$@"; do
		cached "$t" "$iv" && continue
		mkdir -p "$run_dir/$t"
		RUNNER_TEMP=$run_dir/$t GITHUB_PATH=/dev/null sh "$installer" "$t" > /dev/null ||
			fail "couldn't install $t"
		keep "$t" "$iv" "$run_dir/$t/ci-tools"
	done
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
osv-scanner scan source --no-call-analysis=go -r . > "$run_dir/osv.txt" 2>&1 || {
	# 128: no lockfile found, nothing to check.
	[ $? -eq 128 ] || { cat "$run_dir/osv.txt"; fail "osv-scanner: a known vulnerability"; }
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
	zv=${zv#zizmor==}
	if ! cached zizmor "$zv"; then
		# zizmor is one binary that runs from any folder, so only it is
		# kept: a venv holds its own path and wouldn't survive the move.
		mkdir "$run_dir/zizmor"
		{ python3 -m venv "$run_dir/venv" &&
			"$run_dir/venv/bin/pip" -q install "zizmor==$zv" &&
			mv "$run_dir/venv/bin/zizmor" "$run_dir/zizmor/" &&
			"$run_dir/zizmor/zizmor" --version > /dev/null; } || fail "couldn't install zizmor $zv"
		keep zizmor "$zv" "$run_dir/zizmor"
	fi
	config=""
	[ -f .github/zizmor.yml ] && config="--config .github/zizmor.yml"
	# shellcheck disable=SC2086
	zizmor --offline $config .github || fail zizmor
fi

for p in $run; do
	run_part "$p"
done
printf '\nci: passed. Push once; CI on GitHub should pass too.\n' >&2
