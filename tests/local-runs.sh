#!/bin/sh
# Several local runs at once share one cache without breaking each other.
# The downloads are stand-ins (curl, python3 and the tools below), slowed
# down so the runs overlap; no network. ENGINE=path tests another engine.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
runs=6
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
bad() { echo "FAIL: $*" >&2; exit 1; }

# The engine alone in a folder, as a project downloads it.
mkdir -p "$dir/engine" "$dir/bin"
cp "${ENGINE:-$here/engine/ci-local.sh}" "$dir/engine/ci-local.sh"
export XDG_CACHE_HOME="$dir/xdg" STUB="$dir"
cache=$XDG_CACHE_HOME/fennec-ci
PATH=$dir/bin:$PATH
export PATH

# Stand-in for tools/install.sh: writes each tool in two slow steps. The
# tools check nothing, but osv-scanner fails in a repo with a "vulnerable"
# file, naming the repo.
cat > "$dir/install.sh" <<'STUB'
set -eu
bin=$RUNNER_TEMP/ci-tools
mkdir -p "$bin"
for t in "$@"; do
	printf '#!/bin/sh\n' > "$bin/$t.part"
	sleep 0.1
	if [ "$t" = osv-scanner ]; then
		cat >> "$bin/$t.part" <<'TOOL'
echo "scanned $(basename "$PWD")"
sleep 0.2
[ ! -f vulnerable ]
TOOL
	fi
	mv "$bin/$t.part" "$bin/$t"
	chmod +x "$bin/$t"
	"$bin/$t" > /dev/null 2>&1 || true
done
STUB
cat > "$dir/bin/curl" <<'STUB'
#!/bin/sh
for url; do :; done
case "$url" in
*/tools/install.sh)
	head -c 100 "$STUB/install.sh"
	sleep 0.1
	[ ! -f "$STUB/offline" ] || exit 22
	tail -c +101 "$STUB/install.sh" ;;
*/security/action.yml) echo 'zizmor==9.9.9' ;;
*) exit 22 ;;
esac
STUB
cat > "$dir/bin/python3" <<'STUB'
#!/bin/sh
# python3 -m venv FOLDER, with a pip that installs a zizmor
mkdir -p "$3/bin"
cat > "$3/bin/pip" <<'PIP'
#!/bin/sh
b=$(dirname "$0")
printf '#!/bin/sh\n' > "$b/zizmor"
sleep 0.1
echo 'echo zizmor 9.9.9' >> "$b/zizmor"
chmod +x "$b/zizmor"
PIP
chmod +x "$3/bin/pip"
STUB
chmod +x "$dir/bin/curl" "$dir/bin/python3"

i=0
while [ "$i" -lt "$runs" ]; do
	i=$((i + 1))
	mkdir -p "$dir/repo$i/.github/workflows"
	(
		cd "$dir/repo$i"
		git init -q .
		printf 'parts="ok"\nok_paths=.\nok() { true; }\n' > ci-parts.sh
	)
done

start() { (cd "$dir/repo$1" && exec sh "$dir/engine/ci-local.sh") > "$dir/out$1" 2>&1; }
together() { # what
	pids=""
	i=0
	while [ "$i" -lt "$runs" ]; do
		i=$((i + 1))
		start "$i" &
		pids="$pids $!"
	done
	i=0
	for p in $pids; do
		i=$((i + 1))
		wait "$p" || { cat "$dir/out$i" >&2; bad "$1: run $i of $runs failed"; }
	done
	no_leftovers "$1"
}
no_leftovers() {
	for f in "$cache"/run-* "$cache"/*.new; do
		[ ! -e "$f" ] || bad "$1: left $f behind"
	done
}

together "empty cache"
together "full cache"
echo '# a new version' >> "$dir/install.sh"
together "out of date installer"

# Failing scans at the same time each print their own output.
touch "$dir/repo1/vulnerable" "$dir/repo2/vulnerable"
start 1 & p1=$!
start 2 & p2=$!
if wait "$p1"; then bad "a failing scan passed"; fi
if wait "$p2"; then bad "a failing scan passed"; fi
for i in 1 2; do
	[ "$(grep '^scanned' "$dir/out$i")" = "scanned repo$i" ] || bad "run $i didn't print its own scan only"
done
no_leftovers "failing scan"
rm "$dir/repo1/vulnerable" "$dir/repo2/vulnerable"

# A failed download fails the run, also when an older copy is cached.
touch "$dir/offline"
if start 1; then bad "a failed download passed"; fi
no_leftovers "failed download"
rm "$dir/offline"

# A stopped run removes its folder.
# shellcheck disable=SC2016
printf 'parts="ok"\nok_paths=.\nok() { touch "$STUB/started"; sleep 1; }\n' > "$dir/repo1/ci-parts.sh"
(cd "$dir/repo1" && exec sh "$dir/engine/ci-local.sh") > "$dir/out1" 2>&1 &
p1=$!
while [ ! -f "$dir/started" ]; do kill -0 "$p1" || bad "the run ended early"; sleep 0.05; done
# While it runs, another run cleans up nothing.
mkdir "$cache/tool-old-1" "$cache/run-killed"
touch -d '40 days ago' "$cache/tool-old-1"
start 2 || bad "a run beside another failed"
[ -d "$cache/tool-old-1" ] && [ -d "$cache/run-killed" ] || bad "cleaned up while another run was going"
kill "$p1"
if wait "$p1"; then bad "a stopped run passed"; fi
rm -r "$cache/run-killed"
no_leftovers "stopped run"

# Alone, a run removes what's old and keeps what's in use.
mkdir "$cache/run-killed" "$cache/tool-new-1"
start 2 || bad "a run with leftovers failed"
[ ! -d "$cache/tool-old-1" ] || bad "kept an old tool folder"
[ -d "$cache/tool-new-1" ] || bad "removed a recent tool folder"
no_leftovers "cleanup"
echo "local-runs: ok"
